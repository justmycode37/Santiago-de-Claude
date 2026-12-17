#!/usr/bin/env python3
"""Build stations3d/<key>.js: 3D multi-level station models with walking graphs (stations3d/SCHEMA.md).

Usage:
  python tools/build_station3d.py [keys...] [--refresh] [--pbf FILE] [--osm FILE] [--data DIR] [--verbose]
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
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tool_lib import CACHE as CACHE_DIR, ROOT, write_js

try:
    import numpy as np
    import shapely
    from shapely.geometry import LineString, MultiPoint, MultiPolygon, Point, Polygon, box
    from shapely.ops import nearest_points, substring, unary_union
    from shapely.prepared import prep
    from shapely.strtree import STRtree
except ImportError:  # pragma: no cover
    raise SystemExit('build_station3d.py needs shapely 2 (pip install shapely)')

OUT_DIR = os.path.join(ROOT, 'stations3d')
DATA_DIR = os.path.join(ROOT, 'tools', 'station3d_data')
PLATFORMS_JS = os.path.join(ROOT, 'platforms.js')


def zurich_szu_edits():
    """SZU plans 10.1-10.3 (rebuilt Perronhalle, tracks 21/22, and Sihl/Mitte/Limmat escalators)."""
    def xy(u, v):
        scale = 25.4 / (5 * 72 * math.hypot(1, 0.395))
        east, north = (3362 - u) * scale, (v - 1103) * scale
        return [round(88.2 + east + 0.395 * north, 2), round(-46.4 + north - 0.395 * east, 2)]

    line = lambda *pts: [xy(*p) for p in pts]
    edits = [['drop', wid] for wid in (
        107584014, 389882888, 389882890, 389882891, 389882892, 389882894, 389887066,
        389887094, 389887096, 389887103, 1385712663, 389882899, 389882900,
        111425502, 111425507, 302554650, 302554651, 107459422, 302554482, 302554483, 302554484, 1530360444)]
    platform = {'railway': 'platform', 'train': 'yes', 'indoor': 'yes', 'level': '-2.5',
                'ref': '21;22', 'uic_ref': '8503088'}
    outline = line((258, 1150), (1100, 1056), (1400, 1031), (1660, 1025), (2650, 1025),
                   (2940, 1021), (3160, 1011), (3355, 992), (3360, 1040), (3430, 1030),
                   (3430, 1072), (3405, 1072), (3405, 1111), (3319, 1111), (3319, 1135),
                   (3150, 1157), (2950, 1170), (2680, 1176), (1078, 1176), (1078, 1248),
                   (952, 1251), (946, 1169), (700, 1185), (284, 1228), (258, 1150))
    wells = [line((1710, 1064), (1937, 1064), (1937, 1138), (1710, 1138)),
             line((2930, 1055), (3175, 1042), (3179, 1124), (2934, 1137))]
    edits.append(['way', outline, platform, wells])
    for ref, end, points in [
        ('21', 1234955563, line((3200, 984), (2940, 997), (2650, 1001), (1660, 1001), (1400, 1007), (1100, 1032), (258, 1126))),
        ('22', 81967701, line((3100, 1185), (2930, 1195), (2680, 1200), (1105, 1200))),
    ]:
        edits.append(['way', [end, *points], {'railway': 'rail', 'railway:track_ref': ref, 'level': '-2.5'}])
    edits.append(['move', 1234955563, *xy(3393, 962)])
    for wid in (107459419, 107459423):
        edits.append(['tags', 'way', wid, {'level': '-2.5'}])
    for node, u in [(1236630725, 3384), (11292974119, 3340)]:
        edits.append(['move', node, *xy(u, 1089)])
        edits.append(['tags', 'node', node, {'level': '-2.5;-1'}])
    edits.append(['way', line((3150, 1020), (3255, 1015), (3260, 1135), (3155, 1140), (3150, 1020)),
                  {'indoor': 'area', 'level': '-1', 'name': 'Aufgang Sihl'}])
    edits.append(['way', line((2820, 1150), (3050, 1150), (3050, 1240), (2820, 1240), (2820, 1150)),
                  {'indoor': 'area', 'level': '-1'}])
    for name, bottom, top, width, direction in [
        ('Sihl', (2916, 1067), (3178, 1053), 1.35, 'up'), ('Sihl', (2917, 1091), (3179, 1077), 1.35, 'down'),
        ('Sihl', (2918, 1120), (3181, 1106), 2.0, None), ('Mitte', (1952, 1085), (1694, 1085), 2.4, None),
        ('Mitte', (1952, 1123), (1694, 1123), 1.35, 'up'), ('Limmat', (966, 1184), (718, 1200), 1.35, 'down'),
        ('Limmat', (968, 1208), (720, 1224), 1.35, 'up'), ('Limmat', (970, 1236), (722, 1252), 2.0, None),
    ]:
        tags = {'highway': 'steps', 'indoor': 'yes', 'level': '-2.5;-1', 'incline': 'up',
                'width': str(width), 'name': 'Aufgang ' + name}
        if direction:
            tags['conveying'] = 'forward' if direction == 'up' else 'backward'
        elif name == 'Sihl':
            tags.update(highway='construction', construction='steps', opening_date='2026-12-23')
        edits.append(['way', line(bottom, top), tags])
    return edits


LAYERS_4 = ['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson']
LAYERS_3 = LAYERS_4[:3]
CREDITS_SW = ['© swisstopo']
_TAG_ALIASES = {'uic': 'uic_ref', 'pt': 'public_transport'}
STATIONS = {}


def _ntags(kw):
    return {_TAG_ALIASES.get(k, k): (str(v) if k in ('level', 'layer') and isinstance(v, int) else v)
            for k, v in kw.items()}


def dr(*ids): return [['drop', i] for i in ids]
def w0(*ids): return [['tags', 'way', i, {'level': '0', 'wheelchair': 'yes'}] for i in ids]
def wl(lv, *ids, **kw): return [['tags', 'way', i, {'level': str(lv), **_ntags(kw)}] for i in ids]
def wlw(lv, *ids, **kw): return [['tags', 'way', i, {'level': str(lv), 'wheelchair': 'yes', **_ntags(kw)}] for i in ids]
def wu(lv, *ids, **kw): return [['tags', 'way', i, {'level': str(lv), 'incline': 'up', **_ntags(kw)}] for i in ids]
def wd(lv, *ids, **kw): return [['tags', 'way', i, {'level': str(lv), 'incline': 'down', **_ntags(kw)}] for i in ids]
def wuw(lv, *ids, **kw): return [['tags', 'way', i, {'level': str(lv), 'incline': 'up', 'wheelchair': 'yes', **_ntags(kw)}] for i in ids]
def wdw(lv, *ids, **kw): return [['tags', 'way', i, {'level': str(lv), 'incline': 'down', 'wheelchair': 'yes', **_ntags(kw)}] for i in ids]
def nds(*pts): return [['node', n, x, y] for n, x, y in pts]
def mvs(*pts): return [['move', i, x, y] for i, x, y in pts]
def fw(*paths): return [['way', p, {'highway': 'footway', 'level': '0'}] for p in paths]
def fu(lv, *paths, **kw): return [['way', p, {'highway': 'footway', 'level': str(lv), 'incline': 'up', **_ntags(kw)}] for p in paths]
def fd(lv, *paths, **kw): return [['way', p, {'highway': 'footway', 'level': str(lv), 'incline': 'down', **_ntags(kw)}] for p in paths]
def tn(lv, *paths, **kw): return [['way', p, {'highway': 'footway', 'level': str(lv), 'tunnel': 'yes', **_ntags(kw)}] for p in paths]
def stp(lv, *paths, **kw): return [['way', p, {'highway': 'steps', 'level': str(lv), 'incline': 'up', **_ntags(kw)}] for p in paths]
def wyh(pts, tags, holes): return [['way', pts, tags, holes]]


def _tg(et, a, kw):
    t, ids = (a[0], a[1:]) if (a and isinstance(a[0], dict)) else (_ntags(kw), a)
    return [['tags', et, i, dict(t)] for i in ids]


def wt(*a, **kw): return _tg('way', a, kw)
def nt(*a, **kw): return _tg('node', a, kw)
def rt(*a, **kw): return _tg('relation', a, kw)


def ft(lv, *paths, **kw):
    t = {'highway': 'footway', **_ntags(kw)}
    if lv is not None:
        t['level'] = str(lv)
    return [['way', p, dict(t)] for p in paths]


def wy(*a, **kw):
    t, paths = (a[0], a[1:]) if (a and isinstance(a[0], dict)) else (_ntags(kw), a)
    return [['way', p, dict(t)] for p in paths]


def S(key, name, origin, bbox, extent, uics, levels, entrances, *edits,
      level_height=None, layers=LAYERS_4, credits=CREDITS_SW, **kw):
    if level_height is None:
        level_height = abs(levels[-1][0]) if -1 in levels else 4.0
    d = {
        'name': name, 'origin': origin, 'bbox': bbox, 'extent': extent,
        'uics': uics, 'levels': levels, 'level_height': level_height,
        'entrances': [list(e) + ([0] if len(e) == 3 else []) for e in entrances],
    }
    if layers is not None:
        d['layers'] = list(layers)
    if credits is not None:
        d['credits'] = list(credits)
    for k, v in kw.items():
        if k == 'spots':
            v = [list(s) + (['ground'] if len(s) == 3 else []) for s in v]
        elif k == 'area_names':
            v = [list(a) for a in v]
        d[k] = v
    if edits:
        d['osm_edits'] = [e for batch in edits for e in batch]
    STATIONS[key] = d

S('aarau', 'Aarau', (8.0517, 47.3911), (47.3875, 8.045, 47.395, 8.059), (-230, -120, 270, 170),
    ['8502113', '8502996', '8511309'], {-1: (-4.3, 'Lower level'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (main hall)', -20, 70), ('Bahnhof Süd (east underpass)', 60, -14), ('Einstein-Passage (Bahnhofstrasse)', -38, 134, -1),
     ('Hintere Bahnhofstrasse (west underpass)', -87, -59)],
    dr(251896878, 382652603, 382687280, 382687281, 382687282, 1224437248, 382677790, 382677794, 382677798, 33789949), ft(0,
        [2580539552, 3859092856, 3859092848, 2580539539, 2580539537], [3859094167, 2580539552], [3858998679, 3859094157, 3858998682],
        [2580539552, 3859094163, 3859094157, 3858998684],
        [3858998703, 3859094171, 3859094170, 3859094163, 3859092853, 3859094160, 3858998687], [11355558702, 3859094163], indoor='yes'),
    wy([3858998684, 3858998678], conveying='forward', highway='steps', incline='down', indoor='yes', level='0;-1'),
    stp('-1;0', [3858998675, 3858998682], conveying='forward', indoor='yes'), stp('-1;0', [3858998672, 3858998679], indoor='yes'),
    wy([5209809457, 3858801186, 3858801188, 3858801189, 3858801184, 5209800877, 3858801183, 3858801199, 3876305754, 3858714584, 3858714586,
         3858714587, 3858714582, 3858714581, 3858714580, 3858714576, 3858714578, 3858714574, 3858714573, 3858714572, 3876305753,
         12626237952, 12626237951, 386898693, 386898696, 12626237954, 12626237953, 5209800872, 12626237986, 386898705, 12626237985,
         386898659, 12626237978, 12626237979, 386898663, 386898665, 12626237981, 12626237980, 386898667, 12626237983, 12626237982,
         386898668, 386898669, 8099242568, 8099242569, 8099242575, 8099242570, 8099242571, 8099242572, 8099242574, 8099242573, 5209800876,
         3858801202, 5209800875, 3858801196, 3858801194, 5209809457],
        area='yes', level=0, pt='platform', railway='platform', ref='6;11', shelter='yes', train='yes'),
    level_height=4.0, layers=LAYERS_3, credits=None, area_names=[(-75, -5, -1, 'West underpass'), (40, 20, -1, 'East underpass')],
    skip_edges=[['8502113', -26, -95, 'an AVA edge 15 where OSM has no track or platform']])
S('aarburg-oftringen', 'Aarburg-Oftringen', (7.90808, 47.32054), (47.315, 7.9001, 47.326, 7.9161), (-92, -108, 82, 108),
    ['8502000', '8572683'], {-2: (-4.7, 'Underpass'), -1: (-1.9, 'Bahnhofstrasse & Bus'), 0: (0.0, 'Platforms & East Approach')},
    [('Bahnhofstrasse & Bus (west underpass portal)', -16.3, -29.7, -1), ('Bahnhofgebäude (Platform 1 terrace)', -1.0, -39.4),
     ('Steinbillenstrasse (east ramp & stairs)', 3.2, 39.5), ('Bahnhofstrasse Süd (Platform 1 south ramp)', 11.1, -81.0, -1)],
    wlw(0, 195005899, ref='1', train='yes', uic='8502000'), wlw(0, 157748042, ref='2;3', train='yes', uic='8502000'),
    wd('0;-1.14', 637088646, layer=None), wd('0;-2', 637088642, 1235236487, layer=None), wdw('0;-2', 637088641),
    wdw('0;-2', 641885174, layer=None), wu('-1;0', 637088637), wuw('-1;0', 1571387504),
    wlw(-1, 776296821, 776296822, bus='yes', uic='8572683'), wlw(-1, 225856194, 1574814220, 642088134, 1574814223, 1574814222),
    w0(370257282, 642088129, 642088130, 642088131, 642088132, 1235236486, 1590270130, 1235236489, 1363871976, 1363871974, 1363871975,
        641885173, 370257291, 952420814, 1363871973, 1304161461, 225856168, 225856169), dr(225856197, 637088638, 641885172, 1577997372,
        1574814218, 1553423184, 714013823, 1574756644, 714013822, 714013824, 1134033675, 1134033674, 1134033670, 1585601569, 1573161785,
        1304161462, 1304161463, 1553394832, 1574170018, 1574169911, 51731377, 1573161784, 196731197, 225856140, 714013879),
    tn('-1;-1.14', [2346686591, 6006721754], incline='down', indoor='yes'),
    tn('-1.14;-2', [6006721754, 6006721748], incline='down', indoor='yes'), tn(-2, [6006721748, 2346686600], indoor='yes'),
    fu('-1;0', [2081059137, 6044096907, 3739708251]), fw([3739708251, 6006721745, 6006721753]),
    ft(-1, [6006721744, 7243122787, 7243122789, 2081059137], [2346686589, 2081059123, 7243122789], name='Bahnhofstrasse'),
    ft(-1, [14342762439, 7243122786], [14342762438, 7243122788]),
    level_height=2.8, extent_cut=[[-92, -108, -36, -54], [-92, -54, -46, 22], [22, -108, 82, -104], [58, 35, 82, 108], [-92, 68, -86, 108]],
    area_names=[(18, 0, -2, 'Underpass'), (-14, -36, -1, 'Bahnhofstrasse & Bus')])
S('aathal', 'Aathal', (8.76566, 47.33592), (47.3314, 8.7592, 47.3404, 8.7722), (-120, -118, 145, 115),
    ['8503124'], {-1: (-4.7, 'Underpass'), 0: (0.0, 'Platforms'), 1: (8.2, 'Gstalderstrasse bridge')},
    [('Station forecourt (parking)', 60.4, -29.2), ('Gstalderstrasse (station access)', 137.6, -53.7, 0.16),
     ('Gstalderstrasse bridge (south-east)', 83.7, -79.3, 1)],
    wl(-1, 638252430), wu('-1;0', 638252428, 638252429, 638252427), wd('-1;0', 638252431), wl(0, 642088427, 51497647),
    wl(0, 127578785, 127578787, 28144285, highway='footway', oneway=None), wl(0, 28954440, highway='footway'),
    wd('0;0.11', 1188079337, highway='footway'), wd('0.11;0.16', 252581189, highway='footway'), wu('0;1', 641885746),
    wu('0.16;0.33', 748937122, highway='footway'), wu('0.33;0.68', 24306277, highway='footway'), dr(127456460, 1565156074, 1565156075,
        1565156076, 51497639, 1070718415, 127578786, 127583808, 127795235, 27071970, 27072108, 127456472, 740814581, 748937121, 748937127,
        1062941485, 1062941486, 1062941484, 1062941483, 1188079338, 51497663, 1188079347),
    fu('0.68;1', [1410625365, 658248390], bridge='yes'),
    extent_cut=[[-120, -118, 15, -48], [-120, -48, -45, 15], [75, 15, 145, 115]], spots=[], ground=[[60.4, -34.9, 0], [137.6, -53.7, 0.16]])
S('adliswil', 'Adliswil', (8.524075, 47.3123), (47.3078, 8.5176, 47.3168, 8.5306), (-22, -122, 56, 66),
    ['8503096', '8590464'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (east)', 35.4, 10.1, -0.19), ('Bus station (Florastrasse)', 20.5, -60.8, -0.19),
     ('Bus station (south / Albisstrasse)', 32.3, -117.1, -0.19), ('Zipfelweg (west stairs)', -10.2, 22.7, 0.3),
     ('Sonnenbergfussweg (west ramp)', -11.8, -36.5, 0.3)],
    nt(1265111143, level='-1;0'), wl(-1, 111425518, 111425567), wu('-0.78;-0.60', 950312600), wu('-1;0', 120714029, 120714030),
    wl(0, 111425516, 111425572), wu('-0.60;-0.19', 1216837705), wl('-0.19', 1499063923, 813070154, 1037072909, 1127851979),
    wu('-1;0.30', 849735835), wl('0.30', 849735836), wd('0.30;-1', 104129127), dr(120714028, 36889224, 121527851, 121597182, 1199355866,
        1424994881, 847718259, 1373488002, 1216837707, 1216837708, 1216837713, 1216837701, 850638864, 1216837711, 1037072910, 1423124155,
        1423124154, 1013355033, 1423124153, 1423124152, 1055667902, 1055667901, 35936085, 751512620, 1012860026, 104129124, 104129133,
        1192347265), tn(-1, [1352778020, 1265111143], layer=-1), tn('-1;-0.78', [1265111143, 417123653], incline='up', layer=-1),
    ft('-0.19', [13727740359, 1360256670, 13727740360, 10929249607, 1360256666], name='Bahnhofplatz'),
    ft('-0.19', [10311535676, 9349125070, 9553744222], name='Florastrasse'), ft('-0.19', [9553744222, 9553744221]),
    ft('0.30', [7927808052, 1188083690], name='Zipfelweg'),
    layers=LAYERS_3, area_names=[(0, 2.7, -1, 'Underpass')],
    skip_edges=[['8590464', 118.1, -291.8, 'unlettered ATLAS edge 290 m SE beside disused stop Adliswil, Baumgartenweg (8590465) on Albisstrasse'],
        ['8590464', 175.5, -200.1, 'unlettered ATLAS edge 266 m SE with no bus stop in OSM']])
S('affoltern', 'Zürich Affoltern', (8.50926, 47.42074), (47.4194, 8.5068, 47.4224, 8.5112), (-175, -140, 140, 175),
    ['8503008', '8591054'], {-1: (-4.8, 'Underpass'), 0: (0.0, 'Street level')},
    [('Riedenhaldenstrasse (bus stops)', -100, 22), ('Zehntenhausstrasse (north side)', -110, 70)],
    wl('0;-0.7', 107067362, 405316298, 107067364, 1105736986), wl('-0.7', 638225842, 41474203), wl('-1;-0.7', 638225841, 638225844),
    wl(-1, 638225843), dr(186354841),
    level_height=4.0, layers=LAYERS_3, area_names=[(-119, 52, -1, 'Underpass')],
    spots=[(-12.4, 23.4, -4.1, 'bridge'), (-26.0, 3.8, -4.1, 'bridge'), (-32.6, -7.6, -3.4, 'bridge'), (-40.4, -18.8, -2.6, 'bridge'),
        (-35.4, -20.5, -2.8, 'bridge'), (-21.2, -32.8, -0.5), (-22.6, -46.3, 1.3), (-1.5, 40.7, -3.3), (4.5, 53.7, -2.3),
        (10.8, 79.4, -0.8), (20.4, 95.2, -0.9)])
S('affoltern-albis', 'Affoltern am Albis', (8.4462, 47.27586), (47.273, 8.442, 47.2788, 8.4504), (-110, -140, 115, 140),
    ['8502224', '8573178'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (bus station)', 30, 4), ('Alte Obfelderstrasse (underpass)', 2.6, 31.5, 0.64)],
    wl(-1, 184538933), wl('-0.5;-1', 184538935), wl('0;-0.5', 184538932), wl('0;-1', 184172480, 184172483), wt(184172484, level=None),
    wl('-1;0', 184172486), dr(117127407, 117127415),
    level_height=4.0, area_names=[(6, 5, -1, 'Underpass')], spots=[(-2.2, 23.0, 2.0), (2.6, 31.5, 2.4)], ground=[[50, 17, 0], [21, -20, 0]])
S('aigle', 'Aigle', (6.96398, 46.31637), (46.312, 6.9565, 46.321, 6.9715), (-122, -170, 68, 286),
    ['8501400', '8570600'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms & Place de la Gare')},
    [('Place de la Gare (station building)', 0, 34), ('Aigle, gare (Bus & TPC)', 26, 23),
     ('Chemin de Novassalles (west underpass)', -51, 3), ('Chemin de Novassalles (west ramp)', -62, 41)],
    mvs((378200099, -6.0, 18.1)), nds(('bus-a', 15.9, 30.7), ('p1_st_foot', -13.4, 17.0), ('p23_ramp_portal', -27.8, 14.1)),
    rt(18490916, 18494229, level=0, uic='8501400', wheelchair='yes'), wlw(0, 46952164, 46952165, uic='8501400'), w0(46952166, 1202359351,
        1202359352, 1202359353, 1202359354, 1202359355, 1202359356, 1202359357, 1347847332, 1347847333, 1347847331, 1202359350, 32468275,
        56016814, 33283401, 46963126, 47070915, 1257433548, 1286183032), wlw(0, 924421199, local_ref='B', ref='B', uic='8570600'),
    wlw(0, 924421195, 924421196, 924421197, 924421198, uic='8570600'), wlw(-1, 42777402), wu('-0.7;0', 531495400),
    wu('-1;0', 285671852, 46952562), wu('-1;-0.39', 33283397), wlw('-0.39', 59860087), wu('-0.39;0', 41422640), wdw('0;-1', 46952561),
    dr(1348054836, 285671853, 33283398, 42777403, 963170332, 963170333, 1286210317, 1286210318, 1286210319, 674520097, 46951948, 1202359349,
        1213015290, 1213015291, 1286183026, 47070914, 285694908, 46952623, 1340028277, 1340028278, 1340028279, 1340028280, 1340028281,
        1340028283),
    fw([11146644860, 8579527312, 8579527311, 8579583918, 8579583917, 8579527313, 8579527314, 8579527315, 8579527316, 8579527309,
         5152220880],
        ['bus-a', 11146644861], ['bus-a', 8909598678]), wy([[13.5, 36.5], 'bus-a', [18.5, 24.5]], bus='yes', highway='platform', level=0,
        local_ref='A', name='Aigle, gare', pt='platform', ref='A', uic='8570600'), tn(-1, [5159339884, 'p1_st_foot']),
    stp('-1;-0.7', ['p1_st_foot', 12469495961], step_count='7', tunnel='yes'),
    tn('-1;-0.91', [2893316890, 'p23_ramp_portal'], incline='up'), fu('-0.91;0', ['p23_ramp_portal', 2893316893]),
    fu('-1;-0.39', [378200120, 378200237, 378200225, 378200099]), ft('-0.39', [378200099, 743217363]),
    fu('-0.39;0', [743217363, 743217390, 743217392, 11146644863]),
    modes_from_osm=True,
    extent_cut=[[-122, -170, -72, -12], [-122, 62, -98, 185], [18, 86, 68, 286], [-35, 195, 68, 286], [46, -170, 68, -92]],
    area_names=[(-27, 11, -1, 'Main underpass'), (8, 30, 0, 'Place de la Gare')])
S('altdorf-ur', 'Altdorf UR', (8.63132, 46.87565), (46.87, 8.625, 46.881, 8.638), (-72, -172, 72, 260),
    ['8505113', '8573088', '8510105'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Platforms, Bahnhof Ost & Bahnhof West')},
    [('Bahnhofplatz (station concourse & east ramp)', 22.3, 53.4), ('Bahnhof Ost (Bus bays A–F)', 31.7, 28.3),
     ('Bahnhof West (Reussacherstrasse & Bus bays X–Z)', -36.9, 24.5), ('Rynächtstrasse (south Platform 1)', 46.2, -39.1)],
    rt(17331115, 10140172, level=0, train='yes', uic='8505113', wheelchair='yes'),
    wlw(-1, 637117396, 965707986, indoor='yes', tunnel='yes'), wu('-1;0', 637117394, 965996531, 965996529, layer=None),
    wuw('-1;0', 637117393, 965996530), wlw(0, 1326412945, incline=None), wdw('0;-0.32', 1028117549), wdw('-0.32;-1', 637117395, layer=None),
    wlw(0, 1196008740, bus='yes', ref='A', uic='8573088'), wlw(0, 1196008739, bus='yes', ref='B', uic='8573088'),
    wlw(0, 493400118, bus='yes', ref='C', uic='8573088'), wlw(0, 1265135284, bus='yes', ref='D', uic='8573088'),
    wlw(0, 1315926365, bus='yes', ref='E', uic='8573088'), wlw(0, 1265135283, bus='yes', ref='F', uic='8573088'),
    wlw(0, 1195330244, bus='yes', ref='X', uic='8510105'), wlw(0, 1063648308, bus='yes', ref='Y', uic='8510105'),
    wlw(0, 1195330245, bus='yes', ref='Z', uic='8510105'), w0(1028117546, 1028117547, 1028117548, 1196008737, 1196008738, 1315926363,
        1326412946, 1391328436, 1213445586, 1533428853, 1533428854, 1533428855, 1533428856, 1533428857, 1177921358, 1425340428, 965996527,
        965996528, 1317016206, 1317016212), dr(110951937, 1243947850, 1306118611, 1306118613),
    wy([7733672016, 10570697045, 12180234839, 11752724900, 11752724902, 7733672017, 7733672016], area='yes', highway='pedestrian', level=0,
        name='Bahnhof Ost Bus Island'), fw([11098982753, 7733672016], [11098982752, 11752724902], [7733672016, 10570697045],
        [7733672017, 12180234839], [11752724902, 11752724900], [9769963268, 9769963267], [9769963268, 9769963264]),
    extent_cut=[[-72, -172, -32, -30], [58, -172, 72, -48], [62, 58, 72, 260], [25, 118, 72, 260], [-72, 84, -60, 260]],
    area_names=[(-5, 30, -1, 'Underpass')])
S('altstetten', 'Zürich Altstetten', (8.4893, 47.3917), (47.3875, 8.481, 47.3955, 8.4975), (-230, -210, 210, 135),
    ['8503001', '8591056', '8591057'], {-1: (-5.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Station building (Altstetterplatz)', 0, -45), ('Altstetten Nord (Hohlstrasse)', 0, 60)],
    wl(0, 387355820, layer=None), nt(8085496706, level='-1;0'),
    wt(14845254, 387352402, 387352408, 387352409, 387352404, 387352406, 387352407, 14845236, 1327951868, 387352410, level=None),
    level_height=4.0, layers=['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson', 'platform_outlines.geojson'],
    modes_from_osm=True, area_names=[(-15, 5, -1, 'Underpass')],
    spots=[(-123.4, 14.4, -3.9, 'bridge'), (-99.5, 73.4, -3.9, 'bridge'), (-115.6, 34.1, -3.9, 'bridge'), (-107.8, 53.0, -3.9, 'bridge'),
        (-103.8, 62.8, -3.9, 'bridge'), (-102.8, 29.0, -3.9, 'bridge'), (-97.1, 49.0, -3.9, 'bridge'), (-107.4, 64.1, -3.9, 'bridge'),
        (-122.1, 6.7, -2.6), (-97.0, 79.0, -2.8), (-88.0, 92.0, -1.4)],
    ground=[[0, -100, 0], [-60, -130, 0], [-150, -120, 0], [-200, -160, 0], [60, -120, 0], [150, -150, 0], [-40, -190, 0], [100, -60, 0]])
S('amriswil', 'Amriswil', (9.300605, 47.550685), (47.5465, 9.293, 47.555, 9.309), (-218, -72, 215, 44),
    ['8506109', '8587138'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms & Bus Terminal')},
    [('Bahnhofplatz (Station building & underpass)', 105.6, -30.3), ('Station building (Poststrasse 6)', 126.1, -33.0),
     ('Bushof Amriswil (Bays A-F)', 58.2, -33.7), ('Poststrasse West (Platform 1)', 10.5, -24.6),
     ('Nordstrasse (North underpass)', 106.1, 36.1, -0.5), ('Platform 2 North (Ramp top)', 54.6, 1.4)],
    nds(('bus-c', 28.9, -22.7), ('bus-b', 58.2, -33.7), ('bus-a', 74.8, -40.3), ('bus-d', 24.4, -29.3), ('bus-e', 43.2, -38.1),
        ('bus-f', 71.8, -49.2)), wlw(0, 243553213, 243553214, uic='8506109'), nt(6015606269, 6045705751, 6379698384, 6379699185, 6379699186,
        8857158140, 8857158141, 8857158142, 8857158143, 8857947637, bus=None, highway=None, local_ref=None, pt=None, uic=None),
    wlw(-1, 79704239, highway='footway', tunnel='yes'), wlw(-1, 982812254, 963884374, highway='footway'), wlw(-1, 963884373),
    wlw(-1, 963884372, tunnel='yes'), wd('0;-0.45', 638257399), wdw('-0.5;-1', 990083625, highway='footway'),
    wdw('0;-0.5', 638257401, highway='footway'), wd('-0.5;-1', 638257402), wd('0;-0.5', 638257403),
    wlw('-0.5', 954907710, 954907711, 954907712, 972845523, 79704242, highway='footway'), wlw(0, 982812252, incline=None),
    wlw(0, 974765386, highway='footway'), w0(961540845, 961540846, 961540847, 963890205, 963890206, 963924128, 964080212, 681267611,
        770654952, 770654955, 642092967, 957252780, 965954854, 965954855, 965954856, 912458899, 912458901, 956411917, 969795375, 971758995,
        971958948, 971958949, 1055491968, 1055491969, 1055491970, 957166372, 954173251, 954173252, 954173253, 954343806, 982812253,
        978711800, 978711801, 978711802, 974765387, 974765388, 974765389, 970227312, 970227313, 970227314, 960081726, 1273849896, 642092960,
        642092962, 1371849168, 1046173956, 1126744351, 1126744352, 1371849459),
    wl(0, 638257404, 638257407, 960081725, 1273849895, 642092959, 963601016), wlw('-0.5', 731145656, 199273421),
    dr(681267610, 681267612, 681267613, 681267614, 681267615, 638257397, 638257400, 974765384, 974765385, 974765381, 974765382),
    wy([[23.3, -20.4], 'bus-c', [34.5, -25.0]], bus='yes', highway='platform', level=0, local_ref='C', name='Amriswil, Bahnhof',
        pt='platform', ref='C', uic='8587138'), wy([[52.6, -31.4], 'bus-b', [63.8, -36.0]], bus='yes', highway='platform', level=0,
        local_ref='B', name='Amriswil, Bahnhof', pt='platform', ref='B', uic='8587138'), wy([[69.2, -38.0], 'bus-a', [80.4, -42.6]],
        bus='yes', highway='platform', level=0, local_ref='A', name='Amriswil, Bahnhof', pt='platform', ref='A', uic='8587138'),
    wy([[18.8, -27.0], 'bus-d', [30.0, -31.6]], bus='yes', highway='platform', level=0, local_ref='D', name='Amriswil, Bahnhof',
        pt='platform', ref='D', uic='8587138'), wy([[37.6, -35.8], 'bus-e', [48.8, -40.4]], bus='yes', highway='platform', level=0,
        local_ref='E', name='Amriswil, Bahnhof', pt='platform', ref='E', uic='8587138'), wy([[66.2, -46.9], 'bus-f', [77.4, -51.5]],
        bus='yes', highway='platform', level=0, local_ref='F', name='Amriswil, Bahnhof', pt='platform', ref='F', uic='8587138'),
    fw([8857121567, 'bus-c', 'bus-b', 'bus-a', 8936117939], [8831336734, 'bus-d', 'bus-e', 'bus-f', 8857954695], ['bus-c', 'bus-d'],
        ['bus-b', 'bus-e'], ['bus-a', 'bus-f'], ['bus-c', 8882888541], ['bus-b', 8916213187], ['bus-a', 8894476040],
        [8916213187, 6015606267]), fu('-1;-0.45', [8915800538, 6015606265], covered='yes'),
    ft('-0.45', [6015606265, 6015606264], covered='yes'), fu('-0.45;0', [6015606264, 8894476044], covered='yes'),
    wy([8915885894, 6015606271], highway='steps', incline='down', level='0;-0.5'),
    wy([6015606271, 2112200770], highway='steps', incline='down', level='-0.5;-1'),
    extent_cut=[[-218, -72, -12, -18], [160, -72, 215, -42], [130, 12, 215, 44], [-218, 35, -118, 44], [-118, 32, 85, 44]],
    area_names=[(99.5, -12.5, -1, 'Underpass'), (91.0, -20.5, -1, 'Underpass')])
S('andelfingen', 'Andelfingen', (8.67687, 47.59365), (47.5907, 8.6733, 47.5969, 8.6827), (-140, -36, 170, 36),
    ['8506047', '8573196'], {-1: (-4.45, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (bus stops)', 93.6, 29.5), ('Humlikonerstrasse (west underpass)', -64.2, 14.8),
     ('Ob der Gass (west underpass)', -108.5, -22.2, 0.34), ('East underpass (north side)', 151.5, 22.6, -0.17)],
    wl(-1, 61982294, 293897144), wl('-1;0', 69754837), wl(0, 293897146), wl('-0.9', 263379115), wl('-0.9;0', 263379116),
    wl('-0.9;-0.17', 263379114), dr(61982296, 61982305, 293897147), fu('-1;-0.9', [772807038, 834440544, 834440552]),
    fu('-0.9;0', [834440552, 772807026]), ft(None, [772807026, 130240740]), ft('0.34', [834440547, 772807047]),
    fd('-0.09;0.34', [772807047, 772807033, 772807029]), fd('-1;-0.09', [772807029, 7326254555, 772807022]),
    wy([772807047, 2974737420], highway='steps', incline='down', level='0;0.34'),
    wy([2974737420, 834440551], highway='steps', incline='down', level='-1;0'),
    level_height=4.0, extent_cut=[[-70, -36, 170, -15], [118, -15, 170, -1]],
    spots=[(-118.2, -32.9, 3.0), (158.2, 20.1, -1.3), (135.3, 16.8, -0.5), (-112.5, 0.2, -0.7)])
S('andermatt', 'Andermatt', (8.59313, 46.63695), (46.632, 8.5865, 46.642, 8.6005), (-98, -56, 198, 114),
    ['8505165', '8507915', '8573140', '8594474', '8531050'],
    {-1: (-5.3, 'Underground passage (Reuss / Gütsch)'), 0: (0.0, 'Platforms, Bahnhofstrasse & Gütsch-Express')},
    [('Bahnhofstrasse (south passage / lift)', 111.9, 18.0), ('Bahnhofstrasse (historic station building)', 24.6, -5.3),
     ('Bahnhofplatz / Andermatt Reuss (west bus)', -14.0, 47.0, -0.6), ('Andermatt Reuss (east doors)', 52.6, 89.2, -0.6),
     ('Talstation Gütsch-Express (gondola)', 175.1, 95.0)],
    nds(('old-p45-bot', 11.1, 7.3), ('old-p45-top', 6.2, 5.4)), wlw(0, 219957220, ref='4;5', train='yes', uic='8505165'),
    wlw(0, 828154194, ref='6', train='yes', uic='8505165'),
    wlw('-0.6', 1536857919, 646478932, 831611586, 659166939, indoor='yes', tunnel='yes'), wu('-0.6;0', 1098842525, layer=None),
    wt(556579798, 831611584, 831611585, wheelchair='yes'),
    wlw(-1, 554703571, 554703567, 1257731491, 1557675270, indoor='yes', tunnel='yes'), wuw('-1;0', 828154193, layer=None),
    wdw('-0.6;-1', 1257731495, layer=None), wu('-1;0', 1257731494, layer=None), wu('-1;0', 1257731493, conveying='forward', layer=None),
    nt(14157509181, highway='elevator', level='-1;0', wheelchair='yes'), wlw(0, 1557675271, indoor='yes', layer=None, tunnel=None),
    wlw(0, 646478911, covered='yes', layer=None, tunnel=None), nt(10763463344, 7731331014, level=-1), nt(7734070833, level='-0.6'),
    wu('-1;0', 1257731490),
    w0(26824359, 1098842526, 356366054, 321698413, 321552220, 828154192, 828154195, 646478910, 554703568, 554703570, 1257731489, 39493436),
    dr(1556795464, 1556795463, 1422723563, 1422723564, 645485091, 830044969, 646478935, 1111183232, 1257731492, 554703467, 631950061,
        631950058, 302189145, 645485090, 24574521), tn('-0.6', [14159690322, 'old-p45-bot'], indoor='yes', layer=-1),
    stp('-0.6;0', ['old-p45-bot', 'old-p45-top'], step_count='20'), ft(0, [10061160239, [26.5, -2.5]], covered='yes'),
    wy([674976764, 13074896118, 7764115702, 610687812, 6171526976], highway='living_street', name='Bahnhofplatz'),
    ft(None, [473051879, [-14.5, 63.0], 674976764]), tn('-1;0', [7731331019, 10167570811, 7731331018], covered='yes', incline='up'),
    stp('-1;0', [11693325641, 5353086323], conveying='forward', tunnel='yes'), fw([5353086220, [171.2, 91.7], 5309159212],
        [24870517, 473085877, 24870515, 473085625], [24870517, 473085769, [139.0, 2.2], 24870518, 24870520], [5967244069, [90.2, -3.3]]),
    modes_from_osm=True, extent_cut=[[-98, 70, -28, 114], [152, -56, 198, 55], [-98, -56, -50, -52], [25, -56, 152, -28]],
    area_names=[(92.0, 45.0, -1, 'Underground passage')], spots=[(-14.5, 63.0, -3.2), (26.4, 86.6, -3.2), (47.8, 95.4, -3.2)])
S('appenzell', 'Appenzell', (9.40975, 47.32844), (47.323, 9.4017, 47.334, 9.4177), (-138, -62, 68, 60),
    ['8506286', '8578423'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Bahnhofgebäude (main entrance)', -19.3, 21.8), ('Poststrasse (Bus Appenzell, Bahnhof)', -27.2, 41.5),
     ('Bahnhofstrasse Süd (south underpass)', -21.9, -20.2), ('Jakob Signer-Strasse (west crossing)', -130.4, -38.9)],
    nds(('p34_stair_bot', -25.1, -10.37), ('p34_ramp_top', 0.8, -3.34)), wlw(0, 193497070, ref='2', train='yes', uic='8506286'),
    wu('-0.36;0', 1326200392), wlw(-1, 788400457, indoor='yes', layer=None, tunnel='yes'), wd('0;-1', 788400456, layer=None), w0(193497078,
        788400458, 1067119064, 1326200268, 1326200269, 1326200271, 1326200272, 1350935647, 193497076, 38566647, 38566651, 261496159,
        1300760222, 28463693, 1373579712, 1373579714, 1373579715, 1373579716, 1373579718, 1373579719, 1373574585, 1373579722, 1458111450,
        1458111451, 40809921, 1086166885, 26612390, 38566648), wu('-1;-0.53', 1086908582, layer=None, tunnel=None),
    wu('-0.53;0', 1086908583), nt(984724813, level=0, uic='8578423', wheelchair='yes'), wl(0, 1067119058), wlw(0, 1067119061, incline=None),
    dr(193497071, 60099155, 788400455, 193497077, 788400453, 788400454, 720430051, 923087717, 1373579720, 1373579713, 358800844, 358800846,
        1373579717, 1373580807, 1373574584, 796450226, 796450234, 31054012, 40841534, 1373574587, 1373574588, 1373574589, 1373574591,
        1373574592, 1373574595, 1373574596, 1373574597), fd('0;-0.36', [12270462820, 7371045469]),
    fd('-0.36;-1', [7371045469, 7371045473, 7371045475]),
    tn(-1, [7371045475, 2040133246, 7371045474], [2040133246, 'p34_stair_bot'], indoor='yes'),
    stp('-1;0', ['p34_stair_bot', 2040133244], step_count='23', width='2.0'),
    fu('-1;0', [2040133246, [-15.23, -7.68], 'p34_ramp_top'], width='2.0'),
    fw([2040133245, [-26.0, -8.34], [-18.0, -6.14], [-12.0, -4.52], [-6.0, -2.9], 'p34_ramp_top'],
        [2040133243, [-26.0, -12.82], [-18.0, -10.62], [-12.0, -9.0], [-6.0, -7.39], 'p34_ramp_top'], [656404010, 7371045467]),
    fd('0;-1', [7371045467, 7371045468, 7371045474]), ft(0, [1726994751, [3.77, 27.64], 6761144025], name='Bahnhofstrasse'),
    wyh([[-127.71, -40.47], [-126.47, -34.78], [-104.69, -28.86], [34.29, 8.91], [60.66, 16.06], [61.89, 11.24], [42.91, 5.88],
         [35.74, 3.56], [22.6, -0.21], [1.56, -6.17], [-77.57, -27.64], [-103.15, -34.51], [-127.71, -40.47]],
        {'area': 'yes', 'level': '0', 'public_transport': 'platform', 'railway': 'platform', 'ref': '3;4', 'shelter': 'yes', 'train': 'yes', 'uic_ref': '8506286'},
        [[[-33.0, -11.4], [0.2, -2.2], [0.8, -4.5], [-32.4, -13.7], [-33.0, -11.4]]]),
    layers=None, credits=['© swisstopo', 'Amtliche Vermessung Kanton Appenzell Innerrhoden'],
    extent_cut=[[-120, 26, -42, 60], [36, 26, 68, 60], [22, -62, 68, -22]], area_names=[(-24, -6, -1, 'Underpass')])
S('arbon', 'Arbon', (9.43322, 47.510465), (47.506, 9.425, 47.515, 9.441), (-146, -125, 44, 108),
    ['8506308', '8574251', '8507329'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms & Bus Terminals')},
    [('Bahnhofstrasse (East underpass & Platform 1)', 24.8, 51.0), ('Station building (Bahnhofstrasse 48a)', 22.1, 11.0),
     ('Arbon, Bahnhof Ost (Bahnhofstrasse)', 35.8, 79.0), ('Arbon, Bahnhof (Bus terminal A-F)', -78.9, 73.3),
     ('Hamel plaza (West underpass & lift)', -39.5, 54.7), ('Seestrasse (West ramp top)', -12.6, 102.0)],
    nds(('bus-a', -63.1, 82.9), ('bus-d', -78.9, 73.3), ('bus-b', -83.1, 74.9), ('bus-e', -98.6, 65.4), ('bus-c', -103.0, 66.9),
        ('bus-f', -118.4, 57.5), ('bus-ost-s', 24.5, 62.5), ('bus-ost-n', 35.8, 79.0)), wlw(0, 120937588, 120937576, uic='8506308'),
    wlw(-1, 259189671, 467447154, 978870812, 978870813, 979703283), nt(9063110725, level='-1;0', wheelchair='yes'), w0(979703282, 259189670,
        429809690, 467447156, 497138665, 497138666, 497138667, 497138669, 497138685, 497138693, 497138695, 497138697, 259191793, 642093838,
        978499586, 978556960, 978619867, 978619868, 978619870, 978619871, 978619875, 978619876, 978620568, 978620569, 978870811, 978870816,
        979294194, 979704048, 979704049, 979756138, 1308003568, 1308651270, 1332874605, 1364670092, 1583586519, 1583586520),
    wd('0;-1', 259189672, layer=None), wdw('0;-1', 259189669), wu('-1;-0.5', 978870810), wu('-0.5;0', 978870814, 978870815),
    wlw(0, 497138699, highway='footway', oneway=None), wl(0, 641902070, 978619872, 978619873, 978619874),
    dr(497138688, 497138741, 1308442641, 978554304, 1364670107, 1364670108, 497138702), fw([1354781264, 1354781263, 2510554803],
        [7195691230, 'bus-a', 'bus-b', 'bus-c', 9054093789], [10693203345, 'bus-d', 'bus-e', 'bus-f', 9054093789], [10693203345, 'bus-a'],
        ['bus-b', 'bus-d'], ['bus-c', 'bus-e'], [9054614189, 'bus-b']), wy([[-56.0, 85.7], 'bus-a', [-70.2, 80.1]], bus='yes',
        highway='platform', level=0, local_ref='A', name='Arbon, Bahnhof', pt='platform', ref='A', uic='8574251'),
    wy([[-76.0, 77.7], 'bus-b', [-90.2, 72.1]], bus='yes', highway='platform', level=0, local_ref='B', name='Arbon, Bahnhof', pt='platform',
        ref='B', uic='8574251'), wy([[-95.9, 69.7], 'bus-c', [-110.1, 64.1]], bus='yes', highway='platform', level=0, local_ref='C',
        name='Arbon, Bahnhof', pt='platform', ref='C', uic='8574251'), wy([[-71.8, 76.1], 'bus-d', [-86.0, 70.5]], bus='yes',
        highway='platform', level=0, local_ref='D', name='Arbon, Bahnhof', pt='platform', ref='D', uic='8574251'),
    wy([[-91.5, 68.2], 'bus-e', [-105.7, 62.6]], bus='yes', highway='platform', level=0, local_ref='E', name='Arbon, Bahnhof',
        pt='platform', ref='E', uic='8574251'), wy([[-111.3, 60.3], 'bus-f', [-125.5, 54.7]], bus='yes', highway='platform', level=0,
        local_ref='F', name='Arbon, Bahnhof', pt='platform', ref='F', uic='8574251'), ft(0,
        [4887496402, 14408515868, 'bus-ost-s', 4887496403, 9060003331], [8607510184, 'bus-ost-n', 9063113765, 4887496404],
        name='Bahnhofstrasse'), wy([[24.4, 67.5], 'bus-ost-s', [24.6, 57.5]], [[35.6, 84.0], 'bus-ost-n', [36.0, 74.0]], bus='yes',
        highway='platform', level=0, name='Arbon, Bahnhof Ost', pt='platform', uic='8507329'), fd('0;-0.55', [4281538440, 4281538439]),
    ft('-0.55', [4281538439, 4281538438]), fd('-0.55;-1', [4281538438, 2645437936]),
    modes_from_osm=True, extent_cut=[[-146, -125, -18, 28], [-146, 94, -40, 108], [28, -125, 44, -18]],
    area_names=[(-5.0, 54.5, -1, 'Underpass')])
S('arth-goldau', 'Arth-Goldau', (8.55026, 47.04905), (47.0445, 8.5415, 47.0535, 8.5585), (-232, -118, 222, 174),
    ['8505004', '8505063', '8577398'],
    {-1: (-3.6, 'Underpass'), 0: (0.0, 'SBB Platforms & Bahnhofplatz'), 1: (6.7, 'Rigibahn Hochperron (11–12)')},
    [('Bahnhofplatz (station building)', -64, 24), ('Bus terminal (Bahnhofstrasse)', -126, 25),
     ('Rigibahn tower (Bahnhofstrasse)', -180, 9), ('South exit (Güterstrasse)', -12, -74), ('North exit (Centralstrasse)', -28, 68, -1)],
    nds(('p45_e1', 30.0, -6.5), ('p45_e2', 60.0, -11.75), ('p45_e3', 90.0, -15.38), ('p45_e4', 125.0, -18.12), ('p45_e5', 165.0, -20.5),
        ('p45_e6', 205.0, -23.25)), rt(13455205, 8835612, level=0, uic='8505004'), wl(0, 121135463, area='yes', uic='8505004'),
    wl(1, 121140127, uic='8505063'), nt(6002898919, level='0;1', wheelchair='yes'), wu('0;1', 636480996, step_count=None),
    wlw(1, 550430472), w0(636584108), wl(-1, 542058354, 1231995825, 32062927, 1231995824, 1458239814, 1460085859, 1460085860, 1231995826),
    wl(0, 1180159571, 1326274283, incline=None), wdw('0;-1', 636490551), wd('0;-1', 636490552, 1225190027),
    wuw('-1;0', 1004101206, layer=None), wu('-1;0', 1004101203, layer=None),
    wl(0, 1231995816, 1006208098, 121082458, 121082477, 121082512, 121082537, 121082559, 121082570, 636480989, 1326245230),
    wl(0, 636589023, layer=None), wl(0, 1207244556, 1207244557, 550430473, 550431719, incline=None, layer=None, step_count=None),
    wl(1, 60437167, 197634755, 197634756, 197634869), nt(8356747893, highway=None), dr(1244236837, 1244236838, 899174521, 376044882,
        1183976035, 1183976034, 1183976036, 1225190029, 824807373, 1225190028, 824807375, 824807374, 824807376, 32062928, 824807378,
        824807377, 1231995817, 1231995818, 1231995819, 1231995820, 1231995821, 1231995822, 1231995823, 1328700036, 1328700037, 1006208154,
        1006208156, 637116841, 1040902781, 282734971, 1006208145, 1006208146, 1104455146, 282745361, 282745363, 1235253752), fd('0;-1',
        [12271209527, 10961138617, 10995079746, 10961138616, 10995079745, 10995079744, 3793914405, 10995079743, 10995079742, 6002950126,
         10995079741, 3793914391]), wy([10995079739, 10995079783, 10995079740, 3793914391], [359955212, 7701794054, 7701794053, 359955210],
        highway='steps', incline='down', level='0;-1'), fd('0;-1',
        [7701794046, 11361775966, 11361775965, 7701794047, 7701794048, 7701794049, 7701794050, 7701794051, 7701794052], covered='yes'),
    stp('-1;0', [11426892375, 11426892374, 11426892373, 11426892372, 11426892371, 11426892370, 11426892369, 11426892377], step_count='24'),
    fw(['p45_e1', 'p45_e2', 'p45_e3', 'p45_e4', 'p45_e5'], ['p45_e5', 'p45_e6']),
    extent_cut=[[-232, 68, -110, 174], [-110, 128, 60, 174], [55, -118, 222, -48], [-172, -118, -52, -55]],
    area_names=[(-24, -10, -1, 'Main underpass')])
S('au-zh', 'Au ZH', (8.64312, 47.24705), (47.2425, 8.6365, 47.2515, 8.6495), (-165, -92, 165, 32),
    ['8503205', '8590493'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bahnhofplatz (northbound bus stop)', 56.2, -38.5, -0.22), ('Seeweg (lake side)', 101.9, -0.4, -0.42),
     ('Seestrasse (southbound bus stop)', 101.4, -71.6, 0.33), ('Riedhofstrasse', 92.8, -87.0, 0.69)],
    nt(12157691817, layer=None, level='-1;0'), wl('-0.56', 1267531712, layer=None), wl('-0.42', 382243585, 382243588, 1267390396),
    wd('-1;-0.22', 49991789), wl('-0.22', 945295195, 149140222, 642096737), wl('0.33', 702437693, 149140224), wu('-0.56;0.33', 290448187),
    wl('0.33', 1267531716, incline=None), wu('-0.56;0.33', 290448192, layer=None), wu('0.33;0.69', 1267531711), dr(49991780, 49991788,
        702437692, 984905162, 702437694, 984905163, 990533391, 22330575, 24598424, 22329153, 933170330, 933170331, 1267531709, 1267531715,
        148718178, 881367368), tn(-1, [635034160, 12157691817], [635034154, 635034160, 635034164]),
    tn('-1;-0.56', [635034164, 2939701157], incline='up'), ft('-0.42', [635034263, 1345694592]), fd('-1;-0.42', [1345694592, 1345694546]),
    ft(-1, [1345694546, 635034154]), fu('-0.22;0.33', [6596466815, 6596466816, 6596462388, 6596462390, 6596462392, 6596462394]), ft('0.33',
        [6596462394, 6596462393, 6596466814], [2939701152, 6596462395, 6596462398, 6596462397, 6596462396, 9152929379],
        [6596462396, 1621622146]),
    extent_cut=[[-165, -92, 60, -42], [-165, -42, -45, -6], [135, -92, 165, -30]], spots=[],
    ground=[[56.2, -38.5, -0.22], [92.9, -57.1, 0.33], [101.9, -0.4, -0.42]],
    stop_names=[[47.0, -38.0, 'Au ZH, Bahnhof (northbound)', 'bus'], [118.0, -74.0, 'Au ZH, Bahnhof (southbound)', 'bus']])
S('baar', 'Baar', (8.52283, 47.195357), (47.1932, 8.519, 47.1976, 8.5266), (-132, -96, 158, 108),
    ['8502206', '8502798'], {-1: (-4.4, 'Underpass & Bahnhof-Park'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Bahnhofplatz (station building)', 18.5, -18.0), ('Bus terminal (Bays A–E)', 68.5, 0.0), ('Bahnhofplatz West', -22.2, -41.6),
     ('Bahnhof-Park (underpass north-west)', -11.9, 19.1, -1), ('Bahnhofstrasse East', 101.1, 16.9)],
    nds(('conc_e', 18.5, -18.0), ('bus_e_mid', 72.1, -11.5)), wlw(0, 112457727, 112457726, uic='8502206'), wlw(-1, 190795291, 1483880945),
    wd('0;-1', 638963761, 692075961), wdw('0;-1', 638963760, 638963762), nt(12157679195, level='-1;0', wheelchair='yes'),
    wlw(0, 642097006, covered='yes', layer=None, tunnel='building_passage'), wlw(-1, 1349838027, name='Bahnhof-Park'),
    wl(0, 699854906, 699854912, 699854913, 699854914, 699854915, uic='8502798', wheelchair='limited'), wl(0, 642097000, 642097001,
        642097002, 642097003, 642097004, 642097005, 642097007, 1347785309, 190795290, 46521440, 46521439, 87234670, 760886171, 421271324,
        55924345, 1117776110, 30933297, 29448775, 1085120202), dr(699854906, 373978130, 373978131, 508942307, 508942308, 508942310,
        508942311, 968544783, 1349831288, 1587324963, 797691954, 797691953, 1483844864, 797693755, 1117776106, 691535831, 1117776100,
        1259682936, 1422507719, 911886555, 792908492, 792908493, 112466886, 46422899, 1349835838, 1500246260),
    tn(-1, [6021409940, 12157679195], layer=-1),
    ft(0, [6496287207, 'conc_e', 12157679195, 3782339203], [12157679195, 3782339202], covered='yes'),
    fw(['conc_e', [34.0, -16.2], 4686574096], [10223240266, 6572141994, 6572141992, 6572141990, 6572141988, 578309468, 'bus_e_mid'],
        [4686550034, 6572141990], [60404146, 6572138068], [6572141995, 6572141993, 6572141991, 6572141989, 4628995964],
        [6572138070, 4628995964]), wy([6572138068, 'bus_e_mid', 6572138070], bus='yes', highway='platform', level=0, local_ref='E',
        name='Baar Bahnhof', pt='platform', shelter='yes', uic='8502798', wheelchair='limited'),
    modes_from_osm=True, extent_cut=[[-132, 38, -50, 108], [-50, 52, 42, 108], [102, -96, 158, 12], [30, -96, 102, -38]],
    area_names=[(0, 0, -1, 'Main underpass')])
S('baden', 'Baden', (8.307254, 47.475976), (47.472, 8.3015, 47.48, 8.313), (-68, -175, 128, 200),
    ['8503504', '8578914', '8590190', '8572550'], {-1: (-4.5, 'Metro Shop & underpasses'), 0: (0.0, 'Platforms & upper street')},
    [('Bahnhofplatz (Metro Shop)', 104.3, 36.8, -1), ('Bahnhof Ost (Bahnhofstrasse)', 65.1, 40.0), ('Bahnhof West (Langhaus)', -44.1, 60.6),
     ('Postautostation', 90.4, 157.5, -1), ('Unterführung Sterk (west)', -54.0, -108.1, -0.89),
     ('Unterführung Sterk (east)', 7.4, -125.1, -0.78)],
    nds(('ramp23_top', 5.8, 10.5), ('ramp45_top', -9.4, 13.4), ('rampW_top', -7.8, 102.0), ('bw_W', -28.8, -12.2), ('bw_V', -24.4, 11.2),
        ('bw_U', -19.8, 35.0), ('bw_T', -14.6, 63.4), ('bw_S', -10.4, 87.3), ('bw_R', -6.2, 111.0)),
    nt(3896804341, 3896805981, 3896805994, 3896806037, level='-1;0'), wl('-1;0', 386361980, 386361934, 386361987, 386361935, 386361952,
        386361930, 386361971, 386361964, 386361919, 23295469, 386370060, 386370053, 386370056, 386370063),
    wu('-1;-0.5', 386361997, 386361967), wl('-0.5', 386361973, 386362036), wu('-0.5;0', 386361956, 386361928), wu('-1;-0.53', 386361945),
    wl('-0.53', 386362034), wu('-0.53;0', 386361990), wd('-0.53;-0.80', 386403558), wu('-1;-0.80', 386362031), wl(-1, 430408529, 1535559407,
        423304458, 423304460, 386203484, 1226426327, 1226426328, 1226426329, 1226426330, 1226426331, 1226426332, 1226426333, 1226426334,
        1226426335, 1226426336, 1226426337, 1226426338, 1226426339, 1226426340, 1226426341, 1226426342), wl(-1, 8067730, bridge=None),
    wd('-0.20;0', 58482487), wd('-0.69;-0.20', 58482493), wl('-0.69', 58482496), wl(-1, 386203483, 386361994, incline=None),
    wu('-1;0', 175153967), wl('-0.89', 386370059, 386370049, 386370048), wu('-0.89;0', 386370070), wu('-0.89;-0.49', 386370044),
    wl('-0.49', 386370046, 51304868, 51304867, 270425107), wd('-0.49;0', 789288072), wl('-0.78', 386370061, 386370052, 386370047),
    wu('-0.78;-0.32', 386370064), wu('-0.32;-0.20', 386370050), wu('-0.78;-0.29', 386370062), wl(0, 1308346064), wd('-0.33;0', 1308346063),
    wl('-0.29', 386207561, 114671557), dr(22724593, 386361961, 386361992, 386362010, 386361988, 386361954, 386361985, 386362013, 386361966,
        386361940, 386361975, 386362043, 666612260, 386207560, 147132754, 24491546, 33882410, 23109461),
    wy([243748172, 1937157519, 5273544828], highway='pedestrian', level='-0.80', name='Eisenbahnweg'),
    wy([5273544828, 8493188185, 10751449825], highway='pedestrian', incline='down', level='-1;-0.80', name='Eisenbahnweg'),
    fw([6486270209, 1857894297], [6486270211, 1859127792], [6486270213, 1857894293], [6486270215, 1857894290], [6486270208, 1857894299],
        ['bw_W', 7972923835], ['bw_V', 7972923837], ['bw_U', 1859146390], ['bw_T', 1859146398], ['bw_S', 1859146394], ['bw_R', 1859146411],
        [2754461082, 1859146403], [266311067, 266311061]),
    fu('-1;0', [3896805980, 'ramp23_top'], [3896805983, 'ramp45_top'], [3896805986, 'rampW_top']), ft(None,
        [1554803533, 2754461081, 'bw_W', 'bw_V', 'bw_U', 266311063, 266311071, 'bw_T', 3896806023],
        [3896806023, 'bw_S', 'rampW_top', 'bw_R', 2754461082, 266311069, 388204700]),
    tn('-1;-0.89', [3896897366, 426715247], incline='down', indoor='yes'),
    tn(-1, [426715247, 1298377646, 426715255, 1298377693], indoor='yes'),
    tn('-1;-0.78', [1298377693, 1298377609], incline='up', indoor='yes'),
    area_names=[(15, 52, -1, 'Main underpass'), (68, 42, -1, 'Metro Shop'), (108, 32, -1, 'Bahnhofplatz'), (82, 170, -1, 'Postautostation'),
        (-22, -116, -1, 'Unterführung Sterk')],
    spots=[(20.9, -104.6, -1.3), (14.3, -102.4, -1.3), (2.7, -134.3, -1.3), (-7.6, -152.6, -0.7), (36.0, -148.0, -1.3), (25.0, -80.0, -0.9),
        (-59.7, -129.4, -2.2), (-62.8, -129.1, -2.2)])
S('basel', 'Basel SBB', (7.5895, 47.5475), (47.544, 7.583, 47.55, 7.594), (-420, -260, 390, 200),
    ['8500010', '8578143', '8500146'], {-1: (-3.5, 'Lower level'), 0: (0.0, 'Street level'), 1: (6.6, 'Passerelle')},
    [('Centralbahnplatz (main hall)', 5, 34), ('Gundeldingen (Güterstrasse)', -126, -210),
     ('Meret Oppenheim-Platz (Postpasserelle)', 133, -192), ('Centralbahnstrasse (west wing, tracks 30-35)', -128, 44),
     ('Güterstrasse (provisional footbridge)', -238, -90)],
    dr(23585585, 1273058936, 1518317194, 557976342, 1063805094), ft(1,
        [255404727, 1385073077, 1383459828, 1385073064, 1385073071, 1385073054, 1385073057, 1651902725, 1180586380], bridge='yes',
        indoor='yes', layer=2, name='Postpasserelle'), ft(1, [11821830258, 13718663696, 12097008874], indoor='yes', layer=1),
    ft('-1;0', [5380623519, 8828194235, 8828194234]), ft(0, [[90, -47], [99, -55]], covered='yes'),
    level_height=4.0, layers=LAYERS_3, modes_from_osm=True,
    extent_cut=[[-420, 95, -140, 200], [-420, -260, -250, -45], [-420, -260, -175, -190]],
    skip_edges=[['8500146', -98, -127, 'an ATLAS edge of the Güterstrasse tram stop on platform 19/20']])
S('basel-bad', 'Basel Bad Bf', (7.60785, 47.56805), (47.5635, 7.601, 47.5735, 7.615), (-165, -330, 145, 212),
    ['8500090', '8592321'], {-1: (-3.3, 'Bad. Bahnhof-Passage'), 0: (0.0, 'Bahnhofplatz, Hall & Underpasses'), 1: (5.3, 'Platforms 2–11')},
    [('Bahnhofplatz (main hall)', -69.7, -82.6), ('Bahnhofplatz (south hall)', -48.3, -105.6),
     ('Schwarzwaldallee (north hall)', -98.8, -33.0), ('Bahnhofplatz (Tram & Bus)', -35, -168)],
    rt(3194748, 3194749, 3194750, 3194751, 3194752, level=1, uic='8500090', wheelchair='yes'), wl(1, 60353451, 60353454, 60353455,
        116595279, 116596918, 116596927, 116596952, 116596957, 116596962, 317976085, 317998057, 372574778, 658639021, 658639024),
    wlw(0, 237256929, 237256930, 237256931, 379335602, 379335603, 683373276, 1147122126, uic='8592321'), wl(0, 237256937, 237256947,
        237256948, 237256949, 237256951, 237256952, 237256974, 239177983, 239180529, 302123234, 335086524, 374541554, 376051241, 377169970,
        377303294, 377303299, 379335604, 379335605, 379335606, 711149385, 711566559, 727221062, 741131783, 874453775, 1093401479,
        1427964373, 1429089771, 1429089772), dr(1219622004, 302123235, 302123232, 861202522, 861202520, 1427964379, 317998045, 317998044,
        861202517, 861202518, 439371392, 1229072754, 1219621970, 1219621971, 1219621975, 1219621976, 1219622016, 1219622018, 1219622021,
        1219622023, 1219622035, 1219622036, 741626410, 631363718, 1136560163, 94011485, 741626406, 1013479372, 1219621892, 1219621894,
        1219621895, 1219621896, 1219621897, 1219621961, 1219621977, 1219621988, 1219621990, 1219629671, 1219629672, 862828811, 862828812),
    fw([10013652663, 3826334486], [10013652664, 1175378425], [10674310471, 6742281378]),
    level_height=4.3, modes_from_osm=True,
    extent_cut=[[-165, -330, -20, -232], [-165, -190, -108, 40], [-165, 40, -158, 212], [35, 130, 145, 212], [116, -70, 145, 212],
        [136, -330, 145, -70]],
    area_names=[(-64, -142, -1, 'Bad. Bahnhof-Passage'), (-15, 5, 0, 'North Underpass'), (50, -110, 0, 'South Underpass')],
    skip_edges=[['8592321', -211.7, -273.5, 'unnumbered ATLAS edge on Rosentalstrasse 40-46 (130 m SW of Tram G) with no OSM stop/platform and no scheduled departures'],
        ['8592321', 48.9, -223.7, 'unnumbered ATLAS edge sitting on DB rail tracks above Riehenstrasse tunnel (level 1) with no OSM bus/tram stop and no scheduled departures'],
        ['8592321', -66.8, -274.6, 'unnumbered ATLAS edge on Riehenstrasse 167/183 (80 m S of Bahnhofplatz) with no OSM bus stop/platform and no scheduled departures']])
S('basel-dreispitz', 'Basel Dreispitz', (7.60956, 47.53742), (47.5325, 7.6015, 47.542, 7.6155), (-132, -88, 84, 88),
    ['8500136', '8500096'], {-1: (-7.3, 'S-Bahn Platforms 1 & 2'), 0: (0.0, 'Walkeweg Bridge, Tram & Bus')},
    [('Walkeweg Bridge (west, lifts & stairs)', -9.0, -6.2), ('Walkeweg (east, Duggingerhof)', 10.3, 13.4),
     ('Walkeweg / Bus 36, 37, 47', -61.5, -24.7), ('Münchensteinerstrasse (Tram 10/11)', -80.2, -24.8)],
    nds(('walkeweg-s-bus', -34.4, -21.8)), wlw(-1, 179580868, ref='1', train='yes', uic='8500136'),
    wlw(-1, 179580869, ref='2', train='yes', uic='8500136'), wl(-1, 756591290, 756591291, 24435543, 125155625, 24435537, 125155620),
    nt(3817231176, 3817231185, level='-1;0', wheelchair='yes'), wlw(-1, 684963895, 378316812, 378316710, 378317704, 378317706, 642111555),
    wd('0;-1', 378316712, 378316713, 378317705, 378317707), wlw(0, 684963891, 684963893, 684963892, name='Walkeweg'),
    w0(25309854, 148908820, 378316714, 378316715, 378316720, 378317708, 378317703, 148908869, 1495740851, 321723132, 148908909, 1245333737),
    wlw(0, 148908960, 148909033, tram='yes', uic='8500096'), wlw(0, 766709952, 766709953, bus='yes', uic='8500096'),
    dr(1453336245, 1204713789, 1453336244, 1204713787, 1204713785, 378311275),
    ft(0, [3817137862, 'walkeweg-s-bus', 3817231173, 3817231170, 3817231169, 3817231165], name='Walkeweg'),
    fw([3817270774, 273685591, 3817231188], [13328258816, 6169197253], [11165332839, 11165332840], [3817137867, 7160628808],
        [6400736533, 3284890047], [3817137862, 7160628809], ['walkeweg-s-bus', 6400736532]),
    credits=['© swisstopo', 'data.bs.ch'], modes_from_osm=True, extent_cut=[[-132, -88, -75, -45], [-132, 35, -86, 88], [45, 35, 84, 88]],
    stop_names=[[-109.0, 13.3, 'Basel, Dreispitz (Tram 10/11, towards Basel SBB)', 'tram'],
        [-83.4, -18.8, 'Basel, Dreispitz (Tram 10/11, towards Dornach / Aesch)', 'tram'],
        [-55.6, -24.3, 'Basel, Dreispitz (Bus 36/37/47, towards Leimgrubenweg)', 'bus'],
        [-37.6, -19.9, 'Basel, Dreispitz (Bus 36/37/47, towards St. Jakob)', 'bus']],
    skip_edges=[['8500096', -198.4, 47.5, 'ATLAS auxiliary diversion edge (sloid 96:1:97/45) 200 m W on Dornacherstrasse: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', -245.0, 67.4, 'ATLAS auxiliary edge (sloid 96:1:7) 250 m W on Dornacherstrasse: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', -136.8, -49.7, 'ATLAS auxiliary construction edge (sloid 96:1:95) 145 m SW on Leimgrubenweg: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', -157.8, -65.2, 'ATLAS auxiliary construction edge (sloid 96:1:94) 170 m SW on Leimgrubenweg: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', -112.7, -59.7, 'ATLAS auxiliary diversion edge (sloid 96:1:44) 125 m SW on Leimgrubenweg: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', -129.3, -60.8, 'ATLAS auxiliary edge (sloid 96:1:8) 140 m SW on Leimgrubenweg: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', 14.3, -99.5, 'ATLAS auxiliary edge (sloid 96:1:10) 100 m S in a parking aisle off Brüglingerstrasse: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform'],
        ['8500096', -6.8, -122.7, 'ATLAS auxiliary edge (sloid 96:1:11) 123 m S on Münchensteinerstrasse tram track: not in Canton BS 100065 Regelhaltestellen, no OSM stop/platform']])
S('bassersdorf', 'Bassersdorf', (8.62601, 47.4385), (47.4356, 8.6218, 47.4414, 8.6303), (-130, -75, 150, 60),
    ['8503307', '8503700', '8510517'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (north side)', 0, 25), ('South side (underpass)', -2.3, -22, -1)],
    wl(-1, 638970305), wl('-1;0', 104596502), wl('0;-0.6', 638970306), wl('-0.6;-1', 857918785),
    area_names=[(2, 0, -1, 'Underpass')], spots=[(-2.3, -22, -3.6), (50, -33, -1.7), (86.8, -41.3, -1.6), (79.1, -58.6, -2.0)],
    ground=[[0, 25, 0], [-24.7, 34.9, 0], [-101.5, 53.6, 0]])
S('bellinzona', 'Bellinzona', (9.03013, 46.19563), (46.19, 9.022, 46.2015, 9.0385), (-210, -218, 205, 242),
    ['8505213', '8579936'], {-1: (-4.5, 'Underpass & Bus A/B'), 0: (0.0, 'Platforms & Piazzale'), 1: (5.6, 'Footbridges')},
    [('Piazzale della Stazione (station hall)', -88, -51), ('Viale Stazione (Bus C/D)', -146, -75, -0.62),
     ('Bus terminal (Bays A/B)', -162, -130, -1), ('Via Pedemonte (Passerella east)', 33, -33),
     ('Via Henri Guisan (North footbridge)', 20, 62)],
    nds(('upiazz-n', -107.3, -45.5), ('sterrace-top', -132.5, -115.7)), wl(0, 453297245, 453297246, 1120019723, 1227738486),
    wd('0;0.11', 637116500), wuw('-0.38;0', 453278699), wd('-0.33;0', 37699182), wu('-0.42;-0.33', 246307786), wu('-0.62;-0.42', 140607322),
    wu('-0.68;-0.62', 1074960309), wd('-0.82;-0.68', 1236039307), wd('-0.60;-0.42', 1074960304, local_ref='C'),
    wu('-0.62;-0.51', 1074960319), wdw('-0.56;-0.51', 1074960314), wu('-0.56;0', 1074960313), wu('-0.69;0', 1074960322),
    wu('-0.40;0', 1074960323), wl('-0.72', 1074960318), wd('-0.78;-0.67', 1074960317),
    wl(-1, 1227591270, 1227591271, 1227591269, 1245190723, 1225368654, 1225368652), wuw('-1;-0.69', 1227738487), dr(1074960321, 1074960305,
        1120019724, 1120019726, 76111866, 1068908534, 140607331, 35210109, 1557669396, 1557669397, 1195544691, 1195544692, 1195544693,
        1195544695, 1195544697), ft(0, [6967225401, 6967179358], [6967225401, 4500214939], covered='yes', indoor='yes'),
    wy([9859288761, 9859288742, 9859288766, 'upiazz-n', 4500506554, 6967225402, 4500214940, 2178875383, 9859272704, 9859288762, 9859288764,
         9859288761],
        area='yes', highway='pedestrian', level=0), ft('-0.51', [9859272695, 9859272696], covered='yes'),
    fd('-0.51;-0.40', [9859288765, 9859272695]), fu('-0.69;-0.56', [9859288763, 9859288741]), fu('-0.72;-0.62', [9859288747, 1261933592]),
    ft('-0.72', [9859288745, 9859288746], covered='yes'),
    fw([6966884506, 11836798650, 10243824348, 10243824349, 'sterrace-top'], ['sterrace-top', 11383765263]),
    wy(['sterrace-top', 10243824350, 10243824355], highway='steps', incline='down', level='0;-1', step_count='19'),
    extent_cut=[[20, -218, 205, -43], [40, -43, 205, -25], [105, -25, 205, 110], [130, 110, 205, 170], [-210, 25, -45, 242],
        [-210, -50, -168, 25], [-115, -218, 40, -135]],
    area_names=[(-76, -77, -1, 'South underpass'), (-112, -68, 0, 'Piazzale della Stazione')])
S('belp', 'Belp', (7.49852, 46.88888), (46.8835, 7.4905, 46.8945, 7.5065), (-78, -166, 86, 132),
    ['8507076', '8571632'], {-1: (-4.4, 'Underpasses'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Bahnhofplatz (station building & Bus A)', 14.9, 16.3), ('Belpbergstrasse (Bus F & E)', -10.9, 94.1),
     ('Eichenweg (west main underpass)', -19.0, 6.0), ('Hohlestrasse (north-west underpass)', -69.9, 125.1),
     ('Güterstrasse (south-east underpass)', 76.2, -156.2)],
    nds(('bus-e', 36.3, 62.3)), wlw(0, 413733852, ref='1', train='yes', uic='8507076'),
    rt(8646833, level=0, ref='2;3', train='yes', uic='8507076', wheelchair='yes'),
    wlw(-1, 413733846, 413733851, 256331521, 413733841, indoor='yes', tunnel='yes'),
    nt(13957065028, highway='elevator', level='-1;0', wheelchair='yes'), wd('0;-1', 413733845, 256331520, 413733840),
    wu('-1;0', 413733848, step_count='26'), wuw('-1;0', 413733847), wu('-1;0', 413733850, 413733844, 413733843, 256331522, 413733842),
    wu('-1;0', 622826015, layer=None, tunnel=None), nt(7114397680, bus='yes', level=0, ref='A', uic='8571632', wheelchair='yes'),
    wt(28409579, 686624596, 1389357175, 1389357176, 1426232877, 1426232878, 310659599, 1389357177, 1426232879, 1426232880, 1426232881,
        wheelchair='yes'), w0(622826012, 667781939, 667781940, 667781941, 418328214, 418328133, 622823695, 28409584, 418328217, 256331518,
        622823689, 686624595, 722776233, 661584796, 622830028, 249759835, 175194391, 256331523, 1389357171, 1389357172, 667782843,
        667782844), dr(310659616, 667781929, 418328156, 418328143, 28436992, 413083675, 413083677, 413083678, 413083679, 413083680,
        413083685, 249759836, 750609790, 964679410, 1365799961, 1365799962, 1365799963, 1365799964, 28437202, 28409580, 28409595, 28409585,
        28409593, 28409583, 249759833, 294934627, 1298073395, 1298073396, 667910859, 667910860, 667910861, 1524557998, 1561984762,
        1389357173, 28242076), fw([7114397680, 4187602263]), ft(None, [13110630123, 'bus-e', 12861300864], name='Belpbergstrasse'),
    modes_from_osm=True,
    extent_cut=[[-78, -166, -15, -30], [-78, -30, -45, 35], [62, -125, 86, 40], [48, 82, 86, 132], [-15, 112, 48, 132],
        [-78, 128, -40, 132]],
    area_names=[(-5.0, 8.0, -1, 'Main underpass'), (-43.6, 102.9, -1, 'North underpass'), (53.6, -146.2, -1, 'South underpass')],
    spots=[(-1.1, 85.0, -1.6), (2.8, 91.9, -1.9), (36.3, 62.3, -3.5), (38.5, 71.9, -3.5)])
S('bern', 'Bern', (7.4391, 46.9488), (46.9448, 7.43, 46.953, 7.4445), (-620, -350, 285, 390),
    ['8507000', '8507785', '8576646', '8588990', '8579896', '8581351', '8579748', '8571357'],
    {-2: (-8.5, 'RBS station'), -1: (-5.0, 'Lower level'), 0: (0.0, 'Street level'), 1: (6.5, 'Level 1'), 2: (8.2, 'Level 2'),
     3: (17.0, 'Level 3'), 4: (19.8, 'Grosse Schanze'), 5: (21.6, 'University terrace')},
    [('Bahnhofplatz (main hall)', 72, -26), ('Neuengasse', 131, 41), ('Baldachin (Christoffel-Unterführung)', 98, -104),
     ('Bahnhofplatz lift', 97, -82), ('Loeb-Egge', 107, -154), ('Generationenhaus (edge F)', 50, -36), ('Bollwerk (edges G and H)', 98, -5),
     ('Hirschengraben', -98, -240), ('Bollwerk 10 (gallery footbridge)', 101, 161, 1), ('Welle (Schanzenbrücke)', -168, -60, 1),
     ('PostAuto station', -15, 28, 2), ('Grosse Schanze (lifts)', -68, 85, 4)],
    level_height=4.0,
    layers=['heights.json', 'sectors.json', 'spans.json', 'boards.json', 'furniture.json', 'shell_mesh.json', 'shell.geojson',
        'platform_edges.geojson'],
    credits=None,
    opens={'date': '2026-12-13', 'note': 'The new stairs and ramp between platform 3/4 and the main underpass open on 13 December 2026'},
    extend_platforms=['12', '49'], extent_cut=[[-520, -350, -290, -130], [-620, -350, -520, -80], [-620, -40, -520, 390]],
    area_names=[(57, 24, -1, 'Bahnhofshalle'), (110, 36, -1, 'Neuengass-Unterführung'), (-20, 30, -1, 'Main underpass'),
        (75, 60, -2, 'RBS station'), (-30, 20, 2, 'PostAuto station'), (72, -10, 0, 'Main hall'),
        (-290, -40, 1, 'Footbridge to platforms 49/50'), (94, 107, 1, 'Gallery footbridge'), (-69, 90, 3, 'Parking deck')],
    spots=[(-120, -262, -1.1), (-144, -181, 0.6), (-226, -162, -0.4), (-73, -308, -1.7), (150, 40, -0.5), (-219, 138, 18.6),
        (-213, 122, 17.5), (-263, 213, 20.9), (-287, 266, 20.5), (-317, 275, 20.2), (-152, -95, 5.0)],
    notices=[{'text': 'Construction in the main underpass: follow the signs on site'},
        {'text': 'Platform 3/4 is closed for works until 13 December 2026', 'until': '2026-12-13'},
        {'from': '2026-12-13', 'text': 'Track 1 is closed for works until early 2029', 'until': '2029-03-01'}],
    closed=[{'note': 'Platform 3/4 is closed for works until 13 December 2026', 'refs': ['3', '4'], 'uic': '8507000', 'until': '2026-12-13', 'whole': True},
        {'from': '2026-12-13', 'note': 'Track 1 is closed for works until early 2029', 'refs': ['1'], 'uic': '8507000', 'until': '2029-03-01'},
        {'refs': ['2'], 'remark': 'Track 2 is partly closed for works from 13 December 2026 until early 2029', 'uic': '8507000'}],
    exit_names=[[96, -100, 'Baldachin'], [112, -145, 'Loeb-Egge'], [104, -152, 'Loeb-Egge']],
    pois=[['meeting-point', 'Treffpunkt', 74, 17, -1]],
    spot_heights=[['bahnhofplatz_1', 'ground'], ['bahnhofplatz_2', 'ground'], ['bubenbergplatz_1', 'ground'],
        ['bubenbergplatz_2', 'ground'], ['bubenbergplatz_3', 'ground'], ['bollwerk_south', 'ground'], ['bollwerk_mid', 'ground'],
        ['bollwerk_north', 'ground'], ['schanzenstrasse_north', 'ground'], ['grosse_schanze', 'ground'], ['grosse_schanze_uni', 'ground'],
        ['schanzenbruecke_0', 'bridge'], ['schanzenbruecke_1', 'bridge'], ['schanzenbruecke_2', 'bridge'], ['schanzenbruecke_3', 'bridge']])
S('biasca', 'Biasca', (8.9748, 46.35058), (46.3465, 8.9715, 46.3545, 8.978), (-98, -225, 60, 392),
    ['8505209', '8575221'], {-1: (-3.7, 'Underpass'), 0: (0.0, 'Platforms, Forecourt & Bus')},
    [('Via Bellinzona (atrium & underpass)', -58.9, 134.2), ('Station building (Via Bellinzona 7 / Bus A)', -58.0, 154.0),
     ('Via Bellinzona South (Bus B)', -61.5, 100.2), ('Via Dragone (west crossing)', -72.1, 128.4)],
    nds(('p1_atrium_n', -40.5, 138.0), ('up_floor_w', -36.5, 138.7), ('bus_a_s', -62.5, 149.0), ('st_bldg_7', -58.0, 154.0),
        ('bus_a_mid', -65.0, 169.1), ('p1_gap_n', -49.5, 171.0), ('bus_b_mid', -61.5, 100.2)), wlw(0, 215584756, 215584758, uic='8505209'),
    wuw('-1;0', 411733001), wu('-1;0', 411733002), w0(636895731, 1034230293, 1100865496), wd('0;-0.46', 636895733),
    wlw(0, 180316248, oneway=None), dr(636895732, 1090178867, 411733004, 1569764114, 636895735, 636895736, 636895738, 636895739, 636895740,
        636895741, 992314125, 250562823, 249401215, 976863780, 1291687720, 1291687721, 317171767),
    ft(0, [6005201818, [-48.0, 136.8], 'p1_atrium_n'], ['bus_a_mid', [-58.5, 170.0], 'p1_gap_n'], covered='yes'),
    fd('0;-0.46', [9985705829, 6005201820, 6005201819], covered='yes'),
    fd('-0.46;-0.70', [6005201819, [-55.5, 131.5], [-54.5, 133.5], 4133499453], covered='yes'),
    tn('-0.70;-1', [4133499453, 'up_floor_w'], incline='down', layer=-1), tn(-1, ['up_floor_w', 4133499455], layer=-1),
    wy([14299873868, 'bus_a_mid', 'bus_a_s'], bus='yes', highway='platform', level=0, local_ref='A', name='Biasca, Stazione', pt='platform',
        ref='A', uic='8575221'),
    fw(['bus_a_s', 'st_bldg_7', 'bus_a_mid'], ['bus_a_s', 4133499451, 9527680555], ['bus_b_mid', [-49.3, 87.4], [-31.0, 90.0]]),
    ft(0, [9527680555, [-58.0, 118.0], 'bus_b_mid'], [9527680554, 2569888773], name='Via Bellinzona'),
    wy([[-62.5, 106.0], 'bus_b_mid', [-60.5, 93.0]], bus='yes', highway='platform', level=0, local_ref='B', name='Biasca, Stazione',
        pt='platform', ref='B', uic='8575221'),
    credits=['© swisstopo', 'Misurazione ufficiale Cantone Ticino'],
    extent_cut=[[-98, -225, -46, 75], [-98, 228, -94, 392], [-15, 198, 60, 392], [10, 40, 60, 198], [38, -95, 60, 40]],
    area_names=[(-33.0, 139.5, -1, 'Underpass')])
S('biel', 'Biel/Bienne', (7.24294, 47.13243), (47.128, 7.2355, 47.137, 7.2505), (-180, -135, 210, 185),
    ['8504300', '8576391', '8510672'], {0: (0.0, 'Street level'), 1: (4.4, 'Platforms')},
    [('Bahnhofplatz (main hall)', 7, 72), ('Place Robert-Walser (south underpass)', -58, -76),
     ('Bahnhof-Passage (west underpass)', -130, 116), ('Bahnhof-Passage (east)', -68, 94), ('Rue Johann-Verresius (east)', 48, 26)],
    nds(('st1-foot', -8.5, 47.79), ('st67-foot', -28.78, 5.01), ('stw1-foot', -99.06, 89.56), ('west-up-start', -102.32, 94.12)),
    wt(1002200753, 1002200744, 1002200747, 1002200741, 1002200739, 1002200736, 1002200737, incline=None), wl(1, 1422276536, 1422276537,
        1422276538, 1422276539, 1422276540, 1422276541, 1422276542, 1422276543, 1422276544, 1422276545, 1422276546, 1422276547, 1422276548,
        1422276549, 1422276550, 1422276551, 1422276552, 1422276553), wlw(0, 147167262, train='yes'), wl(0, 26943668),
    wt(1152413701, highway='footway'), wt(738595169, 310901553, indoor='yes'), dr(642224358, 1002200751, 642224364, 1002200750, 642224369,
        1002200749, 642224374, 1002200748, 642224385, 1002200746, 642224353, 1002200752, 642224341, 1002200745, 739844582, 1002200743,
        733057641, 733057642, 514462544, 514462546, 514462547, 516209411, 516209412, 516209413, 516209414, 516209416, 755432384, 404646671,
        444567842), fd('1;0', [6046656255, [-1.37, 44.06], 6046656252], [6046656258, [-8.46, 29.77], 6046656240],
        [6046656261, [-15.28, 15.75], 6046656242], [6046656264, [-21.76, 2.03], 6046656244], [6046656271, [-37.39, -13.45], 6046656268]),
    wy([6046656251, 'st1-foot'], highway='steps', incline='down', level='1;0', step_count='24'), tn(0, ['st1-foot', 6046656252],
        ['st67-foot', 6046656244], [6864514346, 'stw1-foot'], ['west-up-start', 6864514346, 6864514345, 6927559685, 6864514343, 6864514342],
        [1688389741, 1688389743], layer=-1), wy([6046656243, 'st67-foot'], highway='steps', incline='down', level='1;0', step_count='26'),
    stp('0;1', ['stw1-foot', 6927519277]),
    wy([6864514348, 'west-up-start'], highway='steps', incline='down', indoor='yes', layer=-1, level=0), fw([10711267473, 10711267474]),
    level_height=4.4, area_names=[(-18, 17, 0, 'Main underpass'), (-115, 65, 0, 'West underpass')])
S('birmensdorf', 'Birmensdorf ZH', (8.43711, 47.35767), (47.3545, 8.4323, 47.3609, 8.4419), (-170, -110, 200, 150),
    ['8502221', '8573718', '8583870'], {-2: (-9.5, 'Bahnhof Süd'), -1: (-4.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Bahnhof)', 111, -74, -0.8), ('Bahnhof Süd (bus stops)', 20, -51, -2.04), ('Path along platform 2 (west)', -13.8, 15.3)],
    wd('-0.84;0', 81676801), wl('-0.84;0', 37886729), wl('-1;0', 81676804), wl('-0.36;0', 82108123), wl(0, 82108125), wu('-1;0', 82108116),
    wl('-0.48;0', 82108121), wd('-1.7;-1.14', 42746211), wl('-2.06;-1.14', 37886730), wd('-2.22;-1.78', 381729789),
    wd('-2.22;-2.06', 1385120590), wd('-2.04;-1.82', 381729783), wu('-2.22;-1.92', 381729785), wl('-2.04', 1385120585),
    wl('-1.82', 1385120586), wl('-2.24', 1453993236, 1130788065, 1385120589, 1385120588), wd('-1.78;-0.47', 380719594),
    wd('-0.99;-0.47', 82108130), wu('-0.89;-0.51', 208741885), wu('-0.89;-0.8', 82108129), wd('-0.47;0', 680771946),
    wu('-0.87;-0.8', 701139610), dr(37886728, 81234783, 387015494, 1385120582),
    tn('-1;-0.84', [444612283, 951778147], incline='down', layer=-1), tn('-1.14;-1', [951778147, 444612284], incline='down', layer=-1),
    level_height=4.0,
    extent_cut=[[-20, 25, 200, 150], [-100, 60, -20, 150], [-170, 85, -100, 150], [60, -15, 200, 25], [100, -30, 200, -15],
        [140, -50, 200, -30], [170, -60, 200, -50], [-170, 0, -130, 40], [-170, -110, -40, 0], [-40, -110, 90, -72], [90, -110, 200, -100]],
    spots=[(7.0, -58.9, -10.8), (2.6, -47.1, -10.8), (32.6, -67.6, -10.9), (105.7, -68.0, -2.0), (102.2, -57.0, -1.2), (186.0, -96.0, -1.1),
        (-149.0, 82.0, -9.0)])
S('bonstetten', 'Bonstetten-Wettswil', (8.468015, 47.325955), (47.3228, 8.4632, 47.3292, 8.4728), (-40, -170, 60, 170),
    ['8502222', '8573726'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Bahnhof)', 31, 10), ('Stationsstrasse (north)', 44, 47.5), ('Station building (south)', 31, -26)],
    wl(-1, 822637097, 86219320, 822637096), wl('-1;0', 86219316, 86219330), wd('-0.61;0', 86219310), wd('-0.89;-0.61', 822637099),
    wd('-1;-0.89', 822637098), wl('-0.51', 822637100), wl('-0.51;0', 86219312), dr(86219322),
    fd('-0.51;0', [1000833480, 1000833433, 1000833448]), fd('-1;-0.51', [1000833448, 1000833514]),
    level_height=4.0)
S('brig', 'Brig', (7.9882, 46.3195), (46.3155, 7.981, 46.3245, 7.997), (-232, -84, 400, 98),
    ['8501609', '8515296', '8501753'], {0: (0.0, 'Bahnhofplatz & Underpass'), 1: (6.1, 'SBB/BLS Platforms')},
    [('Bahnhofplatz (main hall)', -2, -32), ('Bahnhofplatz West (underpass)', -38, -31), ('Viktoriastrasse (south)', -3, -61),
     ('Nordausgang (Rottenpromenade)', -5, 83, 0.84), ('MGB Bahnhofplatz West', -200, -74)],
    nds(('bus-l', 21.0, -35.2), ('sw-plaza', -38.0, -33.0), ('bus-i', -84.0, -32.5), ('bus-j', -103.0, -32.5)), wl('0.42', 750524564),
    wd('0.84;0.42', 305008859), wdw('0.84;0.42', 305008861), wl('0.84', 781268930, 781269912), wu('0.30;0.84', 32357819),
    wu('0.08;0.30', 543991377), wu('0;0.08', 960661098), wl(0, 180541175, train='yes', uic='8515296'),
    wlw(0, 180541176, train='yes', uic='8515296'), wlw(0, 781098201, ref='A;B;C;D;E;F;K', uic='8501753'), dr(310647637, 750524570,
        310647636, 750524569, 310647640, 750524567, 310647638, 750524568, 310647634, 750524565, 310647639, 750524566, 310647641, 310647635,
        310647642, 642203495, 781268926, 960181651, 642203458, 1433320762, 1433320763), fd('1;0', [3161049694, 7017568006, 3161049693],
        [3161049695, 7017568003, 12393371721], [3161049700, 7017568001, 12393371722], [3161049702, 3161049703, 12393371723]),
    wy([3161049692, 7017568005, 3161049693], [3161049697, 7017568004, 3161049696], [3161049698, 7017568002, 3161049699], highway='steps',
        incline='down', level='1;0'),
    tn(0, [3161049696, 12393371721], [3161049699, 12393371722], [3161049693, 12393371725, 3161049696, 3161049699], layer=-1),
    tn('0;0.42', [3161049699, 7017568000], incline='up', layer=-1),
    ft(None, [13088807748, 'bus-l'], [12393407299, 'sw-plaza'], ['sw-plaza', [-38.0, -45.8]], ['bus-i', [-84.0, -45.8]]),
    ft(None, [13088807747, 'sw-plaza', 'bus-i', 'bus-j', 2786813792], name='Bahnhofplatz'),
    level_height=6.1, extent_cut=[[80, -84, 400, -18], [65, 84, 400, 98], [-232, 70, -108, 98]], area_names=[(-2, 10, 0, 'Main underpass')],
    skip_edges=[['8501609', 385, 167, 'Simplon Autoverlad car-loading ramp (Brig Autoquai, Autorampe, toll=yes)']])
S('bruennen', 'Bern Brünnen Westside', (7.3752, 46.944), (46.9422, 7.3715, 46.946, 7.379), (-140, -60, 140, 85),
    ['8516154', '8582262'], {0: (0.0, 'Street level'), 1: (5.0, 'Platform level')},
    [('Gilberte-de-Courgenay-Platz', 24, 18), ('Westside centre', -63, 45), ('Riedbachstrasse', 38, 61), ('Ramuzstrasse', 18, 76),
     ('Winterholzstrasse', 94, 19, 1)],
    level_height=5.0, layers=['furniture.json'], extent_cut=[[-140, 8, -70, 85]], area_names=[(27, 10, 0, 'Underpass')],
    spots=[(89.13, 19.17, 8.13), (93.53, 19.36, 7.9)],
    stop_names=[[13, 19, 'Bern Brünnen Westside, Bahnhof (tram)', 'tram'], [-2, 27, 'Bern Brünnen Westside, Bahnhof (bus)', 'bus']],
    level_shift=[[-400, 5, -45, 300, -1]], squares=[[-10, 40]])
S('brugg', 'Brugg AG', (8.20962, 47.48141), (47.4765, 8.202, 47.4865, 8.2175), (-136, -202, 145, 165),
    ['8500309', '8572464', '8581749'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz / Zentrum (north underpass)', -35, 51), ('Neumarkt (escalator)', -27, 72),
     ('Campus / Windisch (north underpass)', 52, 18), ('Campus / Bahnhofstrasse (south underpass)', -15, -137),
     ('Bahnhofstrasse West (south underpass)', -122, -94)],
    nds(('bus-b', -35.8, 1.3), ('bus-c', -27.1, 16.6), ('cb-lm', -1.28, -112.43), ('cb-kn', 11.69, -89.12), ('cb-i', 23.72, -67.49),
        ('cb-o', 33.21, -50.41)), wlw('-1;0', 386161493), wl('-1;0', 386161491), wl('0;-0.47', 386161455), wl('-0.47;-1', 386161497),
    wl('0;-1', 1550084238), wl('0;-0.46', 386165085), wl('-0.46', 386165103), wl('-0.46;-1', 386165095),
    dr(386161485, 386161488, 386161489, 386161478, 386161467, 1135378111), fw([3894908332, 6521535297], [6179218980, 13651012155],
        [6521527233, 3894908296], [6521527238, 3539849336],
        [10000373343, 10000373348, 'cb-lm', 'cb-kn', 'cb-i', 'cb-o', 10000373355, 10000373344], ['cb-lm', 7294239807],
        ['cb-lm', 7294237871], ['cb-kn', 7294237867], ['cb-kn', 7294237875], ['cb-i', 7294237873], ['cb-o', 7294237868]),
    ft(0, [6521527238, 'bus-b', 'bus-c', 466188862], ['bus-c', 6521527237], name='Bahnhofplatz'),
    tn(-1, [10925320289, 10927386343, 10925320288], indoor='yes'), fu('-1;0', [10925320288, 3894908257, 3894908276]),
    extent_cut=[[-136, 95, 10, 165], [90, 95, 145, 165]], area_names=[(18, 22, -1, 'North underpass'), (-68, -112, -1, 'South underpass')])
S('brunau', 'Zürich Brunau', (8.52616, 47.35167), (47.3503, 8.5241, 47.3528, 8.5282), (-70, -80, 55, 80),
    ['8503086', '8511410'], {0: (0.0, 'Street level'), 1: (5.8, 'Footbridge')},
    [('Allmendstrasse', -6, 7, -0.16), ('Muggenbühlstrasse', 33, 3, 1.41)],
    wl(1, 17052047, 86528958), wl('-0.16;1', 61587937), wl('-0.16;0', 86528956), wl('-0.16', 609261201), wl('0;1', 335370799),
    wl('1;1.41', 86529311),
    level_height=5.8, layers=LAYERS_3, extent_cut=[[20, -80, 55, -25]],
    spots=[(-11, 8, -0.9), (-22, 7, -1.3), (-23, 18, -4.4), (-43, 17, -3.8), (-61, 16, -3.2), (-9, -15, -0.8), (-15, -30, -1.0),
        (-13, -45, -0.8), (-17, 33, -1.1), (33, 3, 8.3), (36, 6, 8.0), (34.5, -9.3, 9.0), (42.5, -0.8, 7.7), (49.4, 4.7, 6.8),
        (50, 21, 7.2)])
S('buchs-daellikon', 'Buchs-Dällikon', (8.43651, 47.45328), (47.4502, 8.431, 47.4566, 8.4403), (-120, -75, 125, 50),
    ['8503527', '8576260'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (north)', -53.2, 26.0), ('South side (bus stop)', 62.0, -24.6), ('Path from the south (underpass)', 114.8, -69.4),
     ('Path from the north (underpass)', 102.2, 43.2)],
    wl(-1, 114315832, 751041407), wd('-1;0', 637104275, 27738871), wl('-1;0', 637104276), wu('-1;0', 114315820, 114315827), dr(114315823),
    wy([1295229221, 1295229065, 1295229254], foot='designated', highway='path', level=-1),
    wy([1295229254, 1295229126], foot='designated', highway='path', incline='up', level='-1;0'),
    level_height=4.0)
S('buchs-sg', 'Buchs SG', (9.47869, 47.16904), (47.1635, 9.4715, 47.1745, 9.4865), (-78, -292, 118, 285),
    ['8509404', '8574041', '8595947'], {-1: (-3.8, 'Underpasses'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building)', -24, -87), ('Bahnhofplatz Bus Terminal (A-G)', -43, -74), ('Bahnhof Nord (8595947)', -58, 19),
     ('Bahnhofplatz South (south underpass)', -1, -193), ('Bunkerweg / Rheinstrasse East (south underpass)', 110, -174)],
    nds(('p2-ramp-portal', 8.43, -54.96), ('p34-ramp-portal', 24.26, -51.13)),
    rt(11215011, 11215012, 11215013, level=0, uic='8509404', wheelchair='yes'), wlw(0, 789844353, ref='A', uic='8574041'),
    wlw(0, 789844358, ref='B', uic='8574041'), wlw(0, 789844359, ref='C', uic='8574041'), wlw(0, 789844356, ref='D', uic='8574041'),
    wlw(0, 789844357, ref='E', uic='8574041'), wlw(0, 789844355, ref='F', uic='8574041'), wlw(0, 789844360, ref='G', uic='8574041'),
    wlw(0, 1168273719, ref='H', uic='8574041'), wlw(-1, 497864566, 1075769485), w0(1303279826), wd('0;-0.65', 1303279827),
    wl('-0.65', 638978155), wd('-0.65;-1', 1303279828), nt(12157691837, level='-1;0', wheelchair='yes'), wd('0;-1', 638978154, 119175181),
    wu('-1;0', 784298358), wdw('0;-1', 1075769486), wl(0, 1072411491, 1072411492, 1072411493, 1081729183, 119079150, 28785396, 1354940260,
        1355330113, 1354944398, 902016286, 902016288, 784298360, 1091228123, 1006078495, 1006078500, 1006081325, 1006078491, 642216902,
        642216903, 642216904, 642216905, 642216906, 642216907, 642216908, 642216909), dr(1081729184, 497864564, 497864565, 1006078497,
        119175176, 1075769482, 1075769484, 1075769480, 1006078496, 638978156, 638978158, 30489770, 30489772, 1159086756, 1159086757,
        1543311880, 162815272, 1029967553, 186388251, 902016290), fw([10864940036, 9839646061], [10864940037, 1336918622],
        [9839646060, 7384784930], [9839646060, 7384784937], [7384784930, 7384784937], [7384784936, 7384784935], [7384784940, 7384784943],
        [7384784942, 7384784939], [7384784938, 7384784944], [7384784931, 7384784941], [7384784930, 7384784943], [7384784937, 7384784939],
        [7384784936, 7384784938], [7384784935, 7384784944], [7384784934, 7384784945], [7384784941, 336457355], [7384784934, 9914312678],
        [7384784945, 9914312678], [9914312674, 9914312677, 9914312678, 9914312679, 9914312680, 9914312681, 9914312675, [-56.4, 14.0]],
        [[-58.7, 23.0], 9914312682, 13729163505], [4893667985, [15.5, -26.5], [17.0, -34.0], [18.5, -41.5], [20.5, -52.5], [25.5, -52.0]]),
    wy([[-56.4, 14.0], [-57.52, 18.79], [-58.7, 23.0]], bus='yes', highway='platform', level=0, name='Buchs SG, Bahnhof Nord',
        pt='platform', uic='8595947'), ft(0, [6021513659, 12157691837], indoor='yes'), tn(-1, [12157691837, 4893667986], indoor='yes'),
    tn('-1;-0.75', [4893667984, 'p2-ramp-portal'], incline='up', indoor='yes'), fu('-0.75;0', ['p2-ramp-portal', 4893667983]),
    fd('0;-0.75', [4893667985, 'p34-ramp-portal']), tn('-0.75;-1', ['p34-ramp-portal', 4893667987], incline='down', indoor='yes'),
    ft(-1, [9865920048, 9865920052, 7326437899]), fu('-1;0', [9865920052, 9865920051, 9865920050, 9865920049, 1970729739]),
    extent_cut=[[46, -155, 118, 285], [62, -292, 118, -200], [-78, -292, -32, -135], [-78, -292, 12, -212]],
    area_names=[(10, -64, -1, 'Central underpass'), (50, -188, -1, 'South underpass')])
S('buelach', 'Bülach', (8.53621, 47.52395), (47.5199, 8.5297, 47.5279, 8.5427), (-150, -150, 150, 150),
    ['8503400', '8503702'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofring (bus station)', 100, -90), ('Schaffhauserstrasse (underpass)', 92, 5, -0.05),
     ('Schaffhauserstrasse, upper (underpass)', 108, 23, 1.0)],
    wt(386957529, 386957525, 386957526, level=None), dr(688391445, 688391444),
    level_height=4.0, area_names=[(50, -14, -1, 'Underpass')], spots=[(92, 2, -0.8), (113, -26, -0.7), (110, 25, 4.1)],
    ground=[[100, -95, 0], [120, -110, 0], [60, -75, 0]])
S('buempliz-nord', 'Bern Bümpliz Nord', (7.39, 46.9459), (46.9443, 7.387, 46.9477, 7.393), (-125, -70, 125, 60),
    ['8504489', '8579523'], {-1: (-3.7, 'Underpass'), 0: (0.0, 'Street level')},
    [('Mühledorfstrasse', -9, -28), ('Fellerstrasse (underpass)', -4, 27, -1), ('Fellergut (underpass)', 24, -67, -1)],
    mvs((14166031860, -5.84, 18.47), (12546099519, -15.06, 16.82), (12706575454, -37.19, 12.5), (12706575455, -30.5, 16.2)),
    nds(('east foot', 3.75, 20.21), ('side foot', -29.64, 14.84)), dr(1355631683, 1372264312, 96140022),
    ft(None, [12546099518, 14166031860], [12546099518, 'east foot'], layer=-2, tunnel='yes'),
    wy([14166031860, 12546099519], ['east foot', [13.0, 21.86]], highway='steps', incline='up'),
    ft(None, [12706575453, 'side foot'], layer=-1, tunnel='yes'),
    wy(['side foot', 12706575454], highway='steps', incline='up', step_count='18'),
    wy({'building': 'train_station', 'building:levels': '4', 'roof:levels': '1'},
        [[-21.25, -5.84], [-22.43, -6.15], [-21.99, -8.58], [-37.49, -11.37], [-57.13, -15.04], [-55.71, -22.89], [-36.04, -19.32],
         [-35.41, -22.74], [-12.75, -18.65], [-14.82, -7.3], [-15.55, -4.75], [-21.25, -5.84]]),
    wy({'building': 'yes', 'building:levels': '1'},
        [[-5.01, -5.54], [-3.71, -5.66], [-2.56, -11.95], [-3.72, -12.5], [11.58, -9.75], [10.31, -2.76], [-5.01, -5.54]]),
    wy([[-13.41, 20.14], [-23.24, 18.37], [-45.49, 14.37], [-44.52, 8.79], [19.36, 20.12], [18.39, 25.71], [-13.41, 20.14]],
        building='roof', height='4'),
    layers=['furniture.json'], credits=['© swisstopo', 'Geodaten Stadt Bern'], extent_cut=[[27, -70, 125, -45]],
    stop_names=[[-26, -39, 'Bern Bümpliz Nord, Bahnhof (station side)', 'bus'],
        [52, -36, 'Bern Bümpliz Nord, Bahnhof (across the road)', 'bus']],
    structures=[[-23.4, 20, -1], [-12, 26, -1], [11.7, -10.9, -1], [9.4, -10.4, -1], [-2.8, 18.8, -1], [2.0, 19.7, -1], [-26.2, 15.9, -1],
        [12.5, -30, -1]],
    links=[[6, -33, 6, -44, 0]])
S('burgdorf', 'Burgdorf', (7.62133, 47.06086), (47.056, 7.613, 47.0655, 7.63), (-206, -64, 210, 52),
    ['8508005', '8576504', '8593265'], {-2: (-4.6, 'Main underpass'), -1: (-3.2, 'East underpass'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building)', 16, -32), ('Bus terminal (Bays A–C)', -30, -44), ('Poststrasse (east underpass south)', 147, -38),
     ('Kirchbergstrasse (main underpass north)', -13, 36, -0.84), ('Kirchbergstrasse (east underpass north)', 139, 49, -0.41)],
    nds(('bus-c-n', -1.7, -51.1)), rt(16113213, 10269514, 10269515, level=0, uic='8508005', wheelchair='yes'),
    rt(16113211, level=0, uic='8576504', wheelchair='yes'), wlw(-2, 34785800, 1426855142, 1426855143), wdw('-2;0', 638978162, 638978163),
    wl('-2;0', 638978164, 638978165), wdw('0;-0.44', 638978167), wd('0;-0.44', 638978168, 638978169),
    wlw('-0.44', 1426855144, incline=None), wdw('-0.44;-2', 1208755578), wlw(-1, 172015937, 1426855145, 1182191655),
    wl('-1;0', 42364833, 42364834), wl('0;-1', 676106643), wuw('-1;-0.62', 272785997), wl(0, 28733926, 642218920, 1146423652, 1182191656,
        1190856827, 1293716146, 1293716147, 1293716148, 1426855146, 1426855147, 1495497762, 1495497764, 171992610, 967227552, 22723636),
    dr(23938408, 171992615, 1472904818, 39403834, 926163508, 1173068884, 1173068885, 1173068886, 1293716150, 1429565420, 1114948015,
        1114948016), fu('-2;-0.84', [259473240, 535985739, 535985742, 535985744, 535985746]),
    fd('0;-1', [340369978, 528874598, 11992560166, 11992560167, 2777081918, 528874596, 528874594]),
    fu('-0.62;-0.41', [13141338314, 13141338332, 2777081921]), fw([11992576870, 'bus-c-n'], [1685775640, [-34.6, -33.5]]),
    wy(['bus-c-n', [-2.8, -55.6]], bus='yes', highway='platform', level=0, local_ref='C', name='Burgdorf Bahnhof', pt='platform',
        shelter='yes', uic='8576504'),
    modes_from_osm=True, extent_cut=[[-206, 20, -35, 52], [30, 26, 125, 52], [-206, -64, -100, -35]],
    area_names=[(6, 5, -2, 'Main underpass'), (152, -5, -1, 'East underpass')])
S('burghalden', 'Burghalden', (8.6926, 47.20867), (47.20517, 8.6876, 47.21217, 8.6976), (-72, -76, 88, 78),
    ['8503287'], {-1: (-4.9, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Burghaldenstrasse (lift & stairs)', 11.4, -13.0), ('Haberächerliweg (south-east underpass)', 13.5, -31.1, -1),
     ('Feldstrasse (north-west stairs)', -30.5, 16.9), ('Platform 2 south-west footpath', -60.8, -47.0)],
    wl(0, 121900468, 121900465, highway='footway', pt=None, railway=None), nt(12233585108, level='-1;0'), wl(-1, 1321992630, 44786589),
    wl(0, 1321992629), wu('-1;0', 153663767), wu('-0.78;0', 25798232), wu('-0.76;0', 153663761), wl(0, 1321992627, step_count='2'),
    dr(44786587, 153663758, 44786588, 153955587, 153663764, 25797387, 68696827, 8081554, 44695948, 44786586, 1272749826, 25557488, 25630438,
        25796924, 25810026, 1277867789, 20001497, 1277867788, 1403056290, 1408439629),
    tn(-1, [567943663, 12233585106, 567943661], layer=-1), tn('-1;-0.78', [567943661, 281395197], incline='up', layer=-1),
    tn('-0.78;-0.76', [281395197, 1663025162], incline='up', layer=-1), fu('-1;0', [567943661, 1663025153, 1663025143]),
    fu('-0.78;0', [281395197, 281395094, 1663025148]), fu('-1;0', [281386136, 281386135], name='Haberächerliweg'),
    fw([1663025148, 281395097]),
    layers=['sectors.json', 'boards.json', 'furniture.json', 'platform_edges.geojson', 'platform_outlines.geojson'])
S('cham', 'Cham', (8.457637, 47.178143), (47.176, 8.4545, 47.1802, 8.461), (-130, -58, 112, 54),
    ['8502203', '8577581'], {-1: (-4.2, 'Underpasses'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Bahnhofplatz / Main underpass (north)', 13.9, 31.4), ('Bus terminal (Bays A–D)', -44.2, -7.6),
     ('Bahnhofstrasse West (west underpass)', -97.0, -31.2), ('Villette Park (south underpass)', 26.5, -17.5, -0.53),
     ('Poststrasse / P+Rail East', 50.2, 44.6)],
    wlw(0, 136022621, uic='8502203'), wl(0, 1485451763, uic='8502203', wheelchair='limited'), wlw(-1, 217429845),
    wuw('-1;0', 759994488, 136022608), wd('0;-1', 136022604, 136022605), wl(-1, 136022610), wu('-1;0', 136022607),
    rt(20047241, level=0, ref='A;B', uic='8577581', wheelchair='yes'), wlw(0, 129876260, 1464183659, 699945529, 129876259, uic='8577581'),
    w0(759994484, 759994487, 759994489, 759994490, 136022612, 1437016452, 1437016453, 1437016454, 1355762787, 1363951009, 1363951121,
        1363951694, 1499442200, 217429841, 217429843, 217429844, 217429849, 136022606, 136022609, 1056034054, 642484997, 642484998,
        642484999, 642485000, 642485001, 642485002), dr(53796571, 53796567, 23495944, 23495940, 880273069, 880258284, 53796565, 53796566,
        880258286, 880273080, 880273079, 880273068, 880273073, 880273074, 136022611),
    ft(0, [[17.5, 18.7], [15.0, 25.0], 9703481656], covered='yes'),
    wy([1492756701, 2266966029, 1492756715], highway='path', layer=-1, level=-1, tunnel='yes'),
    wy([1492756701, 254454672], highway='path', incline='up', tunnel='yes'), ft(None, [254454672, [26.5, -17.5]]),
    wy([1492756691, 1492756688], highway='steps', incline='down', level='0;-1'), stp('-1;0', [1492756688, 1492756685]),
    modes_from_osm=True, extent_cut=[[-130, 22, -45, 54], [48, -58, 112, -14], [-80, -58, -10, -45]],
    area_names=[(18.0, 4.4, -1, 'Main underpass'), (-105.0, -42.5, -1, 'West underpass')], spots=[(24.2, -11.9, -2.2), (26.5, -17.5, -2.2)])
S('chiasso', 'Chiasso', (9.03154, 45.83191), (45.826, 9.0245, 45.8375, 9.04), (-305, -160, 292, 170),
    ['8505307', '8587122'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platforms, Hall & Bus')},
    [('Piazza della Stazione (main hall)', 5.7, 48.5), ('Bus terminal (Bays A & C)', 8.1, 57.9), ('Bus terminal (Bays B & D)', 23.1, 49.1),
     ('Via Giuseppe Motta West', -49.5, 78.8), ('Via Giuseppe Motta East', 79.6, 10.9)],
    wlw(0, 77800014, ref='1;11', uic='8505307'), rt(8475058, level=0, ref='4;5;6', uic='8505307', wheelchair='yes'), wlw(-1, 316776843),
    wuw('-1;0', 1006121110), wu('-1;0', 316776838, highway='steps'), wu('-1;0', 80330938), nt(12157691836, level='-1;0', wheelchair='yes'),
    wlw(0, 1244208744, 1244208743, 1088349913, 1088349912, bus='yes', uic='8587122'), w0(636875439, 594299557, 319698146, 316776839,
        1088349911, 303159034, 321684920, 942926302, 1235790971, 1235790972, 1235790973, 1235790974, 1052739765, 1052740756), dr(1347087482,
        549725396, 252698928, 23063098, 319699836, 594299563, 1332511320, 1332511321, 1457983872, 320652129, 319698147, 594299555,
        1457983871, 319699830), tn(-1, [937542463, 12460929114, 12157691836], indoor='yes', layer=-1),
    ft(0, [12157691836, 12460929119, 12460929118], indoor='yes'),
    modes_from_osm=True,
    extent_cut=[[-305, -160, -100, 10], [-100, -160, 50, -65], [50, -160, 150, -110], [-180, 125, 292, 170], [-80, 95, 292, 125],
        [35, 65, 292, 95], [95, 22, 292, 65], [150, -15, 292, 22]],
    area_names=[(-26, 30, -1, 'Central underpass'), (-2, 37, 0, 'Main hall')])
S('chur', 'Chur', (9.5293, 46.8538), (46.8505, 9.5235, 46.857, 9.5355), (-230, -200, 180, 120),
    ['8509000', '8581044', '8575112'],
    {-2: (-8.4, 'Car park'), -1: (-5.1, 'Underpass'), 0: (0.0, 'Street level'), 1: (4.6, 'Upper level'), 2: (8.2, 'Postautostation')},
    [('Bahnhofplatz (station building)', -24, -51), ('Gürtelstrasse (north underpass)', -47, 67),
     ('Ottostrasse (east underpass)', 137, -33), ('Gürtelstrasse (Postautostation)', -191, -91, 1)],
    wt(24628872, 485085781, 1412157969, 1158517318, 1238154940, level=None), wt(1225923198, incline='up'), nt(6191620546, entrance=None),
    dr(853814450, 244966418, 853814448, 853814429, 244966427, 853814428, 853814421, 244966425, 853814420, 853814413, 244966407, 853814412,
        853814405, 244966431, 853814404, 853333138, 853333139, 853333136, 1033853777, 1418231663, 1187687463), fu('-1;0',
        [7963558424, 7963558420, [-40.62, 22.79], 2522336718], [7963555281, 7963555280, [-31.4, 11.08], 2522336711],
        [7963555266, 7963555265, [-21.48, -1.2], 2522336701], [7963555251, 7963555250, [-11.55, -14.07], 2522336698],
        [7963555235, 7963555234, 11886989212, 2522336692], indoor='yes', layer=-1), ft(1,
        [7962456268, 7962456269, 12977273941, 7959937100, 12977273928, 7962456261, 7959937102, 7962477005, 9524542473, 7962477004,
         7962477003, 7959937121, 7959937128],
        [6051245155, 12977273932, 9524542473], covered='yes', layer=2), ft(1,
        [12977273928, 12977273929, 12977273930, 12977273931, 12977273932, 12977273933, 12977273934],
        [12977273941, 12977273940, 12977273939, 12977273938, 12977273937, 6051245155, 12977273936, 12977273935], layer=2), ft(None,
        [13033188017, 13033188018],
        [11028421183, 13033941342, 11028421184, 11028421185, 11028421186, 11028421187, 11028421188, [-146.3, -60.4]]),
    tn(-1, [6167219578, 2338164228], indoor='yes', layer=-1),
    level_height=3.3, layers=LAYERS_3, credits=None, level_map={'0.5': '1', '1': '2'}, area_names=[(0, 0, -1, 'Underpass')],
    spots=[(-150, -160, 5.2), (-190, -90, 5.0), (-196, -97, 5.0), (-145, -168, 4.9), (-120, -170, 4.4), (-100, -160, 4.0), (-196, -53, 3.0),
        (-189, -54, 3.0), (-175, -60, 4.6), (-160, -62, 4.6), (-191, -66, 4.4), (-230, -80, 2.8), (-215, -29, 1.9), (-144, -4, 1.7),
        (-60, -140, 0.3), (-99, -146, 4.2), (-146, -60, 4.3), (-230, -94, 2.6), (150, -27, 1.0), (160, -49, 1.6), (162, 35, 0.2),
        (174, -18, 0.4), (141, -4, 0.3), (114, -53, 0.8), (169, 120, -1.3), (-186, -56, 4.3), (-133, -162, 4.3), (-128, -167, 4.5)])
S('dachsen', 'Dachsen', (8.613675, 47.66705), (47.66355, 8.60867, 47.67055, 8.61868), (-75, -100, 96, 102),
    ['8506049', '8573455'], {-1: (-6.2, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bahnhofstrasse / Bus stop', 34.7, -3.7), ('Hindergartenstrasse (west underpass)', -19.5, 0.3, -1),
     ('Hindergartenstrasse / Bahnhofstrasse (east)', 36.7, 41.5, -0.19), ('Dorfstrasse (north-east bus stop)', 83.8, 58.4)],
    wt(116950941, area='yes'), wu('-1;-0.60', 86300409, highway='footway'), wu('-0.19;0', 952034076), wd('0;-0.19', 40122773),
    wu('-0.45;0', 639052281), wu('-0.39;0', 481381339), wl(0, 642485731, 642485732, step_count='2'),
    wl(0, 481381342, 952034079, 642485729, 642485730), wt(944545926, 944545927, 952007234, highway='footway', name='Bahnhofstrasse'),
    wt(40122803, highway='footway'), dr(86300411, 642485734, 40123594, 386068479, 857934628, 952034078, 24584821, 78223776, 969562573,
        1489193478, 952034077, 916149071, 916149081, 969562572, 1382926808, 1574164550, 116950940),
    fu('-0.60;-0.45', [1001983354, 6022105882], name='Hindergartenstrasse'),
    fu('-0.45;-0.19', [6022105882, 6504346601, 482849286], name='Hindergartenstrasse'),
    fu('-1;-0.39', [482874384, 4743199623], name='Püntenweg'), ft('-0.39', [4743199623, 3894131966], name='Püntenweg'),
    fu('-0.39;0', [3894131966, 11266785156, 3894131965, 11266785155]), fw([11266785155, 3894131964]),
    wy([984030943, 8744888263, 8798273767, 4743199627], highway='residential', name='Bahnhofstrasse'), ft(None, [8811963125, 10125043229]),
    spots=[(-67.5, -36.0, -5.8), (-19.5, 0.3, -6.3), (36.7, 41.5, -1.2), (35.1, 23.9, -1.5), (36.2, 10.4, -1.0), (38.7, -0.6, -0.8),
        (43.0, -14.9, -0.4), (28.2, 4.6, -0.7), (61.3, 59.3, 0.5), (79.3, 68.2, 0.5), (83.8, 58.4, 0.5)])
S('davos-platz', 'Davos Platz', (9.821207, 46.791693), (46.7875, 9.8145, 46.7955, 9.8275), (-92, -128, 90, 86),
    ['8509073', '8575116', '8509090'], {-1: (-3.8, 'Jakobshornbahntunnel & Cable Car'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz / Talstrasse (station building)', -25.6, 26.3), ('Bahnhofplatz West (Bus & ramp)', -41.8, -18.0),
     ('Talstrasse North (NE underpass)', 20.2, 60.3), ('Jakobshornbahn Valley Station (8509090)', 56.8, 8.1, -1)],
    nds(('p1-ramp-portal', -33.8, -34.8), ('jakobshorn-entry', 65.5, 1.97)),
    rt(11687214, 9903915, level=0, uic='8509073', wheelchair='yes'), wlw(0, 852447899, 852447900, highway='platform', uic='8575116'),
    wl(-1, 712452964), wu('-1;-0.5', 759808879), nt(321799647, level=-1),
    wt({'building:part': None, 'indoor': 'corridor', 'level': '-1'}, 852636738),
    wt({'building:part': None, 'indoor': 'area', 'level': '-0.5'}, 852447895),
    wt({'building:part': None, 'indoor': 'corridor', 'level': '0'}, 852782934),
    wt({'building:part': None, 'indoor': 'room', 'level': '0', 'name': 'Kundencenter'}, 852782932),
    wt({'building:part': None, 'indoor': 'room', 'level': '0'}, 852782936, 852782937, 852782938, 853184690), w0(759808878, 1418291758,
        1418291759, 1418291760, 1435277261, 29263401, 467128429, 1000584502, 759681446, 852447889, 852447890, 852447891, 852447892,
        852447893), dr(759681447, 857867785, 679504937, 679504938, 688343006, 1435277260, 1435277262, 24454875),
    tn('-1;-0.83', [7953734212, 'p1-ramp-portal'], incline='up', indoor='yes', layer=-1),
    fu('-0.83;0', ['p1-ramp-portal', 7096474358, 7096474357, 7096474356], covered='yes', layer=-1),
    ft(-1, [7997722576, 'jakobshorn-entry']),
    wy(['jakobshorn-entry', 321799647], level=-1, name='Davos Platz (Jakobshorn)', pt='platform', uic='8509090'),
    layers=None, extent_cut=[[-92, 46, -12, 86], [22, -128, 90, -24], [-92, -128, -56, -40]],
    area_names=[(-20, -34, -1, 'Jakobshornbahntunnel')])
S('delemont', 'Delémont', (7.34992, 47.36179), (47.357, 7.342, 47.3665, 7.358), (-220, -140, 238, 90),
    ['8500109', '8571965', '8582587'], {-1: (-3.7, 'Underpass'), 0: (0.0, 'Platforms, Forecourt & Bus'), 1: (5.5, 'West overpass')},
    [('Place de la Gare (station building)', 5.3, 37.3), ('Bus terminal (Bays A–E)', -66.0, 42.0),
     ('Place de la Gare East (underpass & lift)', 45.5, 47.2), ('Place de la Poste (Bays J & K)', -108.0, 18.0),
     ('Rue Emile-Boéchat (south underpass & Bus sud)', 83.0, -91.1)],
    rt(8789984, 8789985, level=0, train='yes', uic='8500109', wheelchair='yes'), wlw(-1, 402980887, 402980885, 402980886, 1062592901,
        1062592902, 263496954, 1062555146, 1062555147, 1062576814, 1062555149, 1062555150, 1062555151, 1062555152),
    wuw('-1;0', 631940399, 631940398), wu('-1;0', 402980883, 631940397), wu('-1;-0.5', 1062592903), wl('-0.5', 1062592905),
    wu('-0.5;0', 1062592904, 1062592906), nt(9761648055, 9761340348, level='-1;0', wheelchair='yes'), w0(1062592900, 27163027, 27163029,
        37116570, 843810070, 930183029, 881195365, 881195364, 881195363, 881195362, 881195361, 257888356, 1241377355, 843810069, 1077408305,
        238131541, 1062592899, 238125118, 238125120, 1077408304, 1077408302, 1062576815, 1062555148, 1062555153, 1062555154, 1062555155,
        1062555156, 60684539, 238254477, 1422286018, 1422286019, 1422286020, 1422286021, 1422286022, 1422286023, 1422286024, 1422286025),
    wd('0;-1', 86822207), wl(1, 238254478, 1077395127, 1077395128), wu('0;1', 632193170, 632193168), wlw(0, 631546301, 631546300, 631546299,
        631546298, 631546297, 923029219, 923029244, 923029248, 923029240, 923029234, bus='yes', uic='8571965'),
    dr(238254481, 930183020, 930183021, 930183025, 1432237368, 1432237370, 1240593766, 1062537213),
    wy([1288858407, 12442389302, 2460966206, 12442375277, 12442375278, 2460966208, 12442375276, 12442375274, 2460966192, 2460966193,
         12442375275, 2460966194, 12442375279, 2460966195, 2460966196, 9761648053, 2460966197, [161.9, 57.7], [161.3, 60.3], 5963782953,
         2765365442, 5963782932, 5967112862, 2460966211, 9761648064, 9761648049, 9761648058, 9761648052, 5963782933, 9734593315, 2460966200,
         1288858278, 5963782923, 5963782925, 1288858407],
        area='yes', level=0, name='Delémont', pt='platform', railway='platform', ref='1', shelter='yes', train='yes', uic='8500109'),
    ft(0, [298019448, 9734593305, 9734593315], indoor='yes'), fw([5963876472, 5963876459], [5963876470, 5963876457],
        [5963876468, 5963876455], [5963876466, 5963876453], [5963876464, 8195791270], [5963876471, 5963876460], [5963876463, 5963876452],
        [6318193055, 8625219377], [6318193056, 5963876461], [6318193057, 8195791270], [6318193058, 298019499], [8568477570, 11534075401]),
    modes_from_osm=True,
    extent_cut=[[-220, 62, 150, 90], [-220, 15, -145, 62], [-220, -140, -142, -116], [-125, -140, 72, -104], [72, -140, 115, -102],
        [115, -140, 238, -20]],
    area_names=[(62, -18, -1, 'Central underpass'), (-155, -50, 1, 'West overpass')])
S('dielsdorf', 'Dielsdorf', (8.460195, 47.481715), (47.4785, 8.4554, 47.4849, 8.465), (-115, -145, 100, 160),
    ['8503315', '8573277'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Bahnhof)', -92.7, 124.1), ('Niederhaslistrasse (north underpass)', -0.7, 108.0, -0.42),
     ('Station building', -68.8, 86.9)],
    wd('-0.905;0', 642487051), wl('-0.82;0', 352557048), wl('-0.44', 697501476), wl('-0.44;0', 639060198),
    dr(352557046, 352557045, 352557047, 255533170, 352557050, 255533169, 642487049, 642487050),
    wy([3583216409, 6048369827], foot='designated', highway='path', incline='up', layer=-1, level='-1;-0.905', tunnel='yes'),
    wy([6048369827, 6310185602], foot='designated', highway='path', incline='up', layer=-1, level='-0.905;-0.82', tunnel='yes'),
    wy([6310185602, 3583216404, 3583216410], foot='designated', highway='path', incline='up', layer=-1, level='-0.82;-0.72', tunnel='yes'),
    wy([10082817294, 282748012, 6473275960], foot='designated', highway='path', level='-0.42'),
    wy([6473275960, 3583216409], foot='designated', highway='path', incline='down', level='-1;-0.42'),
    wy([3583216410, 3583216405], foot='designated', highway='path', incline='up', level='-0.72;-0.44'),
    wy([3583216405, 3583216406, 6550479564], foot='designated', highway='path', incline='up', level='-0.44;0'),
    ft(None, [1328302578, 6550479545]),
    level_height=4.0, extent_cut=[[-115, -145, -28, 40], [-28, -145, 10, -30], [15, 95, 100, 160], [-50, 125, 100, 160]],
    spots=[(-15.9, 121.3, -1.9), (-12.6, 111.8, -1.6), (-5.5, 107.8, -1.9), (-11.3, 118.3, -1.8)])
S('dietikon', 'Dietikon', (8.40499, 47.40578), (47.4018, 8.3985, 47.4098, 8.4115), (-120, -200, 180, 130),
    ['8503508', '8587020'], {-1: (-5.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (west side)', -30, 10), ('South underpass, west (Limmattalbahn)', 17, -89), ('South underpass, east', 87, -80),
     ('Zentralstrasse (north underpass)', 23, 84)],
    wl('-0.8', 36738055), wl('0;-0.8', 105931857, 105932442, 105932446, 36816303, 1531526068),
    nt(8778539777, 9724554539, 8778539775, 9724554538, 10833994335, level='-1;0'),
    fw([8778539777, [24.6, -106.3]], [9724554539, [35.7, -98.1]], [8778539775, [53.5, -91.2]], [9724554538, [68.6, -89.7]]),
    level_height=4.0, area_names=[(50, -94, -1, 'South underpass')])
S('dietlikon', 'Dietlikon', (8.61937, 47.42002), (47.4171, 8.6151, 47.4229, 8.6236), (-130, -175, 85, 150),
    ['8503306', '8588314'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Street level'), 1: (7.8, 'Footbridge')},
    [('Bahnhofstrasse (station building)', -20, 20), ('Claridenstrasse (underpass)', 25.7, -6.3, -0.74),
     ('North underpass, east side', 68.7, 126.7, -0.87), ('Bahnbrüggli, Claridenstrasse', -31, -127.1, 0.35),
     ('Bahnbrüggli, Dornenstrasse', -123.6, -121.8, 0.88)],
    wl('-0.74', 14007937, 387338512), wl('0;-0.74', 387338516), nt(3906390705, 1240354110, 132843078, 1240354109, level=None),
    level_height=4.0, area_names=[(8, 20, -1, 'Underpass')],
    spots=[(27.9, 9.3, -3.4), (25.7, -6.3, -2.8), (38.6, 138.4, -2.9), (-31, -127.1, 3.1), (-45.9, -168.1, 2.3), (-123.6, -121.8, 6.0)],
    ground=[[-33, 0, 0], [-20, 20, 0]])
S('dornach-arlesheim', 'Dornach-Arlesheim', (7.61116, 47.48955), (47.485, 7.606, 47.494, 7.617), (-62, -166, 36, 124),
    ['8500118', '8500692'], {-1: (-3.0, 'Underpasses'), 0: (0.0, 'Platforms, Tram & Bus')},
    [('Amthausstrasse (station building)', -14.1, -104.4), ('Dornach, Bahnhof (Bus & Tram)', -11, -35),
     ('Austrasse (east underpass)', 15, -2), ('Bahnhofstrasse (south underpass)', 19, -114)],
    nds(('tram-gk-mid', -10.5, 29.0)), wlw(0, 177497664, 177497663, uic='8500118'),
    wlw(0, 379902467, 379902472, 379902468, 379902469, 379902471, 379902470, 379902473, uic='8500692'), wlw(-1, 525425696, 32134679),
    wu('-1;0', 525425695, 525425692, 32134678, 42669905), wu('-0.5;0', 525425698), wu(0, 525425691), wuw('-1;0', 170083313), w0(25188834,
        25622647, 27733286, 379902490, 382675497, 382675499, 382675500, 382675501, 406024488, 406024496, 525425690, 583035430, 639060237,
        639060240, 663860626, 768274863, 863997586, 863997587, 863997588, 863997589, 863997590, 1117459204, 1306523861, 1422287416,
        1422287417, 1422287418, 1422287419, 1422287420, 1422287421, 1422287422, 1422287423, 1422287424, 1422287425, 1446244661, 1446244662,
        1446244663, 1458677956, 1459486209, 1459486210, 1459486211, 1459486212, 1459486213, 1459486214, 1459486215),
    dr(1240255029, 525425697, 525425693, 80596564, 382675498), wy([11522931998, 'tram-gk-mid'], covered='yes', level=0, local_ref='K',
        name='Dornach Bahnhof', pt='platform', railway='platform', ref='K', tram='yes', uic='8500692'), wy(['tram-gk-mid', 11522931999],
        covered='yes', level=0, local_ref='G', name='Dornach Bahnhof', pt='platform', railway='platform', ref='G', tram='yes',
        uic='8500692'), fw([13385746954, 6213752560, 6213752568, 11522931998], [11522931999, 1879258486]),
    fu('-1;-0.5', [5111447221, 5111447222], covered='yes'), ft('-0.5', [5111447222, 5111447225, 5111447223], covered='yes'),
    fu('-0.5;0', [5111447223, 6213752565, 5111447224], covered='yes'), fu('-1;0', [5111447216, 5111447217], covered='yes'),
    ft(0, [5111447217, 6213752546], covered='yes'), fu('-1;0', [360732399, 274589687, 4081527209, 274589686]),
    modes_from_osm=True, extent_cut=[[-62, 50, -34, 124], [-62, -166, -42, -55], [24, -100, 36, 124]],
    area_names=[(2, -33, -1, 'Central underpass'), (7, -152, -1, 'South underpass')],
    skip_edges=[['8500692', 100.8, -319.5, 'ATLAS bay L sits 335 m SE on residential Rainweg (brg=0) with no OSM bus/tram stop, no platform, and no scheduled departures'],
        ['8500692', 92.5, -329.4, 'ATLAS bay M sits 342 m SE on residential Rainweg (brg=0) with no OSM bus/tram stop, no platform, and no scheduled departures']])
S('duebendorf', 'Dübendorf', (8.62298, 47.40046), (47.3976, 8.6187, 47.4034, 8.6272), (-145, -95, 150, 85),
    ['8503128', '8587653', '8590548'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Platforms'), 1: (1.2, 'North side')},
    [('Station building (bus station)', 7.5, -31), ('South-west (underpass, Bahnhofstrasse)', -33, -53, -0.69),
     ('North side (lift and stairs, Ueberlandstrasse)', 30, 22.7, 1), ('North-east (underpass, Wangenstrasse)', 85.8, 23.5, 1),
     ('Path under the railway (west end)', -138.7, 81.5, -1.79)],
    wl('0;-1', 85255866, 162363184), wt(60826818, level=None), wl('-1;1', 1144695289), wt(44934670, layer=-1, tunnel='yes'),
    wt(105307655, step_count=None), dr(149481330, 1144695290, 312650425, 639067263, 639067262, 723982428), tn(-1,
        [565449829, 11606541763, 11606541764, 1366943238, 1366943242, 761495943, 761495960, 1366943251, 11606541752, 11606541753,
         1366943252, 10654472049, 10091839526],
        foot='designated', layer=-1),
    ft(None, [10091839526, 4546660927, 1366943259, 1366943261], foot='designated', layer=-1, tunnel='yes'), stp('-1;1',
        [10091839526, 10091839522, 3185181833, 3185181831, 3185181829, 3185181830, 3185181832, 3185181834, 3185181835, 3185181836,
         10654472073, 10654472074, 3185181838]), wy([6790031821, 6790031822, 565825596, 5271530230],
        [473709397, 565463448, 473709398, 1599246857, 565463451, 9533247829, 473709399, 565463452, 1599246856, 11573575513, 11573575516,
         6403467981, 6403467984, 4546660941, 4242516686, 4546660942, 6516153545, 6516153546, 748319800, 11573575501, 11573575491,
         11573575494, 473709413, 11573575489, 11573575476, 473709414, 11573575487, 6953057655, 473709415, 6953057656, 473709416, 473709417,
         566507795, 566507789, 11271505052, 5491980139, 566585548],
        foot='designated', highway='path'),
    wy([5271530230, 569773384, 473709397], foot='designated', highway='path', layer=-1, tunnel='yes'),
    level_height=4.0, area_names=[(0, -15, -1, 'Underpass')],
    spots=[(60.5, 28.7, -1.1), (63.2, 27.9, -1.2), (85.8, 23.5, 1.3), (61.7, 34.1, -1.3), (63.4, 43.4, 2.5), (61.1, 56.6, 3.5),
        (-33, -53, -2.9), (4.7, -29.4, -0.6), (20, -52, -0.7), (-136.1, 80.1, -7.3, 'bridge'), (-138.7, 81.5, -7.4, 'bridge'),
        (-115.7, 93.6, -7.0), (-88.9, 94.5, -5.6), (-60.6, 87.4, -3.4), (-31, 69.4, -1.7), (-13.9, 55.4, -0.8), (20.2, 32, 0.8),
        (69.7, -4.2, 1.4), (91.7, -13.6, 1.8), (140, -40, 3.0)],
    ground=[[24.6, 13.8, 1], [30, 22.7, 1], [42.7, 12.5, 1]])
S('effretikon', 'Effretikon', (8.68668, 47.42581), (47.4218, 8.6802, 47.4298, 8.6932), (-110, -130, 120, 130),
    ['8503305', '8575918'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Station building (bus station)', -12, 2), ('East side (underpass)', 73, -28)],
    wt(777152926, level=None),
    level_height=4.0, area_names=[(30, -12, -1, 'Underpass')], spots=[(75, -30, -0.5), (100, -50, -1.5), (100, 0, -0.4), (30, 60, -0.5)],
    ground=[[-30, 0, 0], [-30, -50, 0], [-60, 30, 0], [-30, -100, 0]])
S('eglisau', 'Eglisau', (8.515, 47.57264), (47.5692, 8.5098, 47.5756, 8.5202), (-170, -75, 180, 80),
    ['8503402', '8510939'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Eglisau, Bahnhof)', 107.1, 36.1, -0.66), ('Station building (forecourt)', 104.2, -6.5),
     ('Bahnhofstrasse (west forecourt)', 86.8, 0.0, -0.14), ('Bahnhofweg (east)', 147.7, -18.4, -0.21)],
    wu('-1;-0.80', 175935757), wl('-0.30;-0.07', 639068685, layer=None), wd('-0.43;-0.30', 639068687),
    wt(97597438, 97597436, 175934503, highway='unclassified'), wt(872980240, highway='path'), dr(175935763),
    fd('-0.43;0', [1864969614, 1864969616, 1864969617]), ft('-0.43', [1864969617, 1864969615]), fd('-0.80;-0.43', [1864969615, 1864969612]),
    level_height=4.0,
    spots=[(86.8, 0.0, -1.1), (93.3, -2.3, -1.2), (96.3, 5.8, -1.5), (107.1, 36.1, -2.7), (147.7, -18.4, -1.3), (7.3, 56.6, -5.0),
        (-64.4, 69.0, -4.6)])
S('elgg', 'Elgg', (8.86391, 47.49858), (47.4948, 8.8584, 47.5023, 8.8694), (-145, -45, 98, 48),
    ['8506014', '8581613'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Street level'), 1: (4.1, 'Stutzstrasse')},
    [('Bus stop (Elgg, Bahnhof)', -28.8, -25.8), ('Bahnhofstrasse (south-east ramp)', 15.1, -21.9),
     ('Äntenschnabel (north underpass)', -18.3, 18.5, -1), ('Stutzstrasse (north)', 4.3, 38.4, 1)],
    nds(('p1_join', 11.5, -11.2)), wl(-1, 319327933), wd('-1;0', 603789569, 603789571), wd('-0.75;0', 637109054),
    wd('-1;-0.75', 1279867111), wu('-0.79;0', 319327906), wd('-1;-0.79', 1064571247), wu('-1;-0.31', 319327912), wu('-1;1', 1435027742),
    wl(1, 1435027743, 1478870769, 29209560), dr(319327957, 319327910), fw([11880919539, 'p1_join', 11880919540], [3257412382, 'p1_join']),
    fu('-0.31;0', [3257412419, 6199255465, 13190179712], name='Äntenschnabel'),
    fu('0;1', [13190179712, 13190179621, 3257412423, 3257412418, 3257412422], name='Äntenschnabel'),
    level_height=4.0, extent_cut=[[80, -45, 98, -14], [25, 16, 98, 48]], ground=[[-42.3, -27.6, 0], [15.1, -21.9, 0], [-89.4, -16.1, 0]],
    stop_names=[[-42.1, -24.0, 'Elgg, Bahnhof (west bay)', 'bus'], [-32.3, -27.3, 'Elgg, Bahnhof (east bay)', 'bus']])
S('emmenbruecke', 'Emmenbrücke', (8.28201, 47.07113), (47.066, 8.275, 47.076, 8.2895), (-72, -252, 152, 72),
    ['8502021', '8573028', '8589989', '8595906'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Platforms, Forecourt & Bus')},
    [('Bahnhofstrasse (station building & Bus G/H)', 29.4, -71.7), ('Underpass North-East (Schützenmattstrasse)', 38.3, 3.2),
     ('Hochdorferstrasse (Bahnhof Ost Bay J)', 122.7, -31.6), ('Bahnhofplatz (Bahnhof Süd Bays A–D)', 65.4, -199.3)],
    wlw(0, 87342184, train='yes', uic='8502021'), rt(18354171, level=0, train='yes', uic='8502021', wheelchair='yes'), wlw(-1, 87230814),
    wuw('-1;0', 167300996, 1558129048), wd('0;-0.5', 167300995), wl('-0.5', 167300998), wd('-0.5;-1', 167300994),
    wlw(-1, 1339110195, incline=None), wu('-1;0', 637111639), wdw('0;-1', 87342229),
    wlw(0, 1058298009, 179311122, 27546914, 33291241, 1339101815, highway='footway'),
    wlw(0, 1013064617, 779241625, 779241626, 779241624, 1411186606, bus='yes', uic='8595906'), w0(167300997, 642496067, 642496069,
        642496070, 736483243, 575023566, 1564081160, 356571661, 25455062, 1421754558, 1421754559, 1422532411, 424534724, 1411186609,
        1560114161, 1411186610, 1411186605, 1411186604, 1411186603, 1411186607, 1411186608, 1411187001, 1411187002, 779241622, 1091884835,
        1013064613, 1013064614, 1013064615), dr(107022611, 1296458249, 1296458250, 33291179, 33291168, 424534723, 1453821970, 1453821971,
        1453821972, 1560114162, 1560114163, 1560114164, 676854450, 1553207945, 1553207946, 1553207947, 1553207948, 99024281, 575023569,
        1311938917, 32599900), fw([9345893775, 310668184], [1015661572, 12966539009], [4239421312, 4239421314], [4239421314, 4239421308],
        [7276082776, 9346419427], [13073037656, 9347038568]),
    modes_from_osm=True, extent_cut=[[-72, -252, -2, -55], [-72, -55, -35, 5], [52, 15, 152, 72], [115, -252, 152, -116]],
    area_names=[(32, -30, -1, 'Central underpass'), (60, -210, 0, 'Bahnhofplatz (Bahnhof Süd)')])
S('enge', 'Zürich Enge', (8.5307, 47.36402), (47.3605, 8.5245, 47.3675, 8.537), (-95, -160, 115, 155),
    ['8503010', '8591058', '8591059'], {-1: (-4.4, 'Underpasses'), 0: (0.0, 'Street level'), 1: (5.0, 'Bederstrasse')},
    [('Tessinerplatz (station building)', 45, 20), ('Bederstrasse (bridge)', -15, 65, 1), ('Grütlistrasse (west side)', -36, 40, 1)],
    level_height=4.0, layers=LAYERS_3, extent_cut=[[-95, -160, -28, 12], [-28, -160, -14, -40], [-14, -160, 0, -100]],
    area_names=[(-10, 45, -1, 'North underpass'), (12, -38, -1, 'South underpass')],
    spots=[(-40, 40, 6.1), (-45, 60, 5.9), (-60, 0, 8.0), (-54, -22, 7.8), (-53, -27, 7.1), (-69, 27, 6.1), (-67, 21, 7.2), (-20, -60, 7.0),
        (-52, 87, 4.4), (0, 80, 4.8), (-4, 92, 4.8), (20, 78, 4.0), (10, 110, 3.4)])
S('erlenbach', 'Erlenbach ZH', (8.59183, 47.305645), (47.3026, 8.5868, 47.309, 8.5962), (-105, -145, 95, 152),
    ['8503102', '8587965'], {-1: (-5.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Bahnhof)', -37.4, 13.1), ('Bahnhofstrasse (south, ramp)', -38.3, -14.4),
     ('Drusbergstrasse (under the railway)', -68.1, 139.1, -1)],
    nds(('stairW', -24.2, 8.5)), wl('-0.83;0', 445383074, 445383075), wd('-0.83;-0.32', 639070877), wl('-0.32;0', 639070876, 639070875),
    wl('-1;0', 115537890), wl(-1, 115537837), dr(445383072, 445383073, 109146114, 15242419),
    wy([4428215677, 'stairW'], highway='steps', incline='down', level='-0.83;0'), tn('-0.83', ['stairW', 4428215683, 4428215676]),
    level_height=4.0,
    extent_cut=[[89, -145, 95, -104], [69, -104, 95, -53], [38, -53, 95, -10], [16, -10, 95, 21], [1, 21, 95, 85], [-29, 85, 95, 120],
        [-50, 120, 95, 152], [-105, -145, -50, 20], [-105, 20, -70, 50], [-105, 50, -90, 95]],
    spots=[(-80.7, 129.6, -5.6), (-55.9, 143.9, -4.9), (-99.3, 117.2, -5.7), (-40.3, 1.2, -0.8), (-47.4, 21.5, -0.8), (-51.1, 28.4, -0.9),
        (-37.2, -22.9, -1.3), (-73.0, 69.9, -2.1), (-67.8, 60.0, -1.4), (-92.4, 105.2, -5.0), (-52.5, 67.7, -0.7), (-76.6, 118.0, -0.9)])
S('erstfeld', 'Erstfeld', (8.65114, 46.81932), (46.814, 8.644, 46.825, 8.658), (-130, -234, 160, 260),
    ['8505114', '8577386'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Platforms & Bus')},
    [('Gotthardstrasse / Station breezeway', -46.9, 139.4), ('Bus terminal (Erstfeld, Bahnhof)', -37.2, 118.3),
     ('Gotthardstrasse North (Schlossbergstrasse)', -57.7, 168.1), ('Gotthardstrasse South (Schmiedgasse)', -21.8, 117.7)],
    nds(('bus-mid', -37.2, 118.3)), rt(10218513, 10218514, level=0, train='yes', uic='8505114', wheelchair='yes'),
    wlw(-1, 280071377, indoor='yes', tunnel='yes'), wd('0;-1', 280071371),
    nt(2842461951, highway='elevator', level='-1;0', wheelchair='yes'), nt(9811195765, level=0), w0(490072664, 779920461, 779920462,
        779920463, 779920464, 1157181083, 1157181089, 1157181090, 1157181091, 1157181093, 1233790699, 1422499573, 1422499571, 696569299,
        1443068697, 1443068699), dr(280071373, 1070812097, 828484351, 1233779142, 1233779143, 1233779144, 1233779145, 1233779146,
        1498878066, 1498878067, 1498878068, 99202608, 637077041, 637077043, 1514039014),
    fd('0;-1', [2842461946, [-68.19, 106.47], 9826707770, 9826707771]), tn(-1, [9826707771, 2842461948], indoor='yes', layer=-1),
    wy([7734125751, 'bus-mid'], bus='yes', highway='platform', level=0, local_ref='B', name='Erstfeld, Bahnhof', pt='platform', ref='B',
        uic='8577386'), wy(['bus-mid', 7734125750], bus='yes', highway='platform', level=0, local_ref='A', name='Erstfeld, Bahnhof',
        pt='platform', ref='A', uic='8577386'), fw([10761127055, 7734125751, 'bus-mid', 7734125750, 11449213861]),
    modes_from_osm=True,
    extent_cut=[[-130, -234, -20, -40], [-130, -40, -68, 80], [32, 35, 160, 260], [-15, 165, 32, 260], [-48, 222, -15, 260]],
    area_names=[(-66.0, 125.0, -1, 'Underpass')])
S('europaplatz', 'Bern Europaplatz', (7.4066, 46.9437), (46.942, 7.404, 46.9456, 7.4095), (-170, -130, 180, 170),
    ['8504108', '8507082', '8580939'], {-1: (-6.1, 'Platforms 1/2'), 0: (0.0, 'Street level'), 1: (5.0, 'Platforms 3/4')},
    [('Europaplatz', 5, 0), ('Freiburgstrasse (east)', 112, -13), ('Freiburgstrasse (west)', -70, -92), ('Bahnstrasse', 157, 52)],
    level_height=5.0, layers=None, decks=[[-4, -100, 13.5, 'A12 viaduct']])
S('fehraltorf', 'Fehraltorf', (8.750175, 47.385075), (47.3819, 8.7456, 47.3883, 8.755), (-110, -95, 110, 95),
    ['8503302', '8573507'], {-1: (-3.0, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stops (Bahnhof)', -1.9, 27.5), ('Bahnhofstrasse (east)', 33.5, 48.6),
     ('Forecourt (south-west, Am Talbach)', -61.9, -39.3, -0.64)],
    wl(-1, 29240622, 29240621), wl(0, 742730681), wd('-1;0', 27250380), wl('-0.53;0', 172333407), wu('-1;0', 108748100),
    wd('-0.3;0', 172333415), wl('-1;-0.3', 172333416),
    level_height=4.0, spots=[(-29.6, -6.7, -2.3), (-44.2, -18.3, -1.6), (-61.9, -39.3, -1.8), (-21.5, 43.7, -0.6)])
S('feldbach', 'Feldbach', (8.78187, 47.23879), (47.2345, 8.7755, 47.243, 8.7885), (-158, -68, 165, 82),
    ['8503109', '8575971'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platforms'), 1: (6.0, 'Rütigass bridge')},
    [('Bus bay (Feldbach, Bahnhof)', 109.8, 25.6), ('Bahnhofstrasse (south)', 98.3, -5.2),
     ('Bahnhofstrasse (north-east bus stop)', 121.9, 17.5), ('Rütigass bridge (north)', -25.3, 10.4, 1)],
    nds(('p2_stairs_join', 102.3, 43.1)), wl(-1, 120187961), wd('-1;0', 639073953, 639073954, 120187964),
    wl(0, 642513440, 642513441, 642513442, 120187982, 642513439, 1279666735, 760134371, 25148330, 38961195, 1271758426, 1033948136),
    wl(0, 760134369, access=None, highway='footway', oneway=None), wl(0, 760134368, 397470420, highway='footway'),
    wl(1, 1033948130, 1033948135, 493491445), wu('0;1', 114315577), wd('0.32;1', 1033948133), wu('0.17;0.32', 1033948128),
    wu('0;0.17', 493513478), wd('0;0.67', 760134370), wu('0.67;1', 9654167), dr(120187971, 323996925, 1186318382, 120187955, 9828827,
        9828826, 1149199734, 847269332, 493515219, 9654168, 25727262, 25752443, 37955489, 120187968, 324013352, 1033948129, 1033948131,
        1033948132, 1033948134, 847271032, 1148808012, 1279666731), fw([1348194156, 1348194181],
        [1348194048, 11415147854, 11415147855, 9525295838, 11415147856, 9525295831, 11415147857, 1348194062, 11415147858, 11415147853,
         11415147859, 4854025937, 11415147860, 11415147852, 11415147851, 11415147850, 1348194137, 'p2_stairs_join', 7908375961, 1295222842],
        ['p2_stairs_join', 6022336223], [4002639837, 1033993638, 1348194128], [11018695043, 75563840]),
    fd('-1;0', [1348194181, 1348194223]), ft(None,
        [11018695042, 11018695043, 11018695044, 11018695045, 11018695046, 11018695047, 11018695051, 11018695048, 11018695049, 11809815130]),
    wy([9525295846, 1348194095, 75563554], highway='unclassified', level=1),
    extent_cut=[[-158, 22, 20, 82], [20, 52, 95, 82], [105, -68, 165, -20]], spots=[],
    ground=[[118.8, 19.3, 0], [105.6, 1.1, 0], [136.0, 25.5, 0]],
    stop_names=[[94.5, 22.1, 'Feldbach, Bahnhof (bus bay)', 'bus'], [136.0, 27.6, 'Feldbach, Bahnhof (Bahnhofstrasse north-east)', 'bus'],
        [96.7, 1.1, 'Feldbach, Bahnhof (Bahnhofstrasse south)', 'bus']])
S('frauenfeld', 'Frauenfeld', (8.89643, 47.55805), (47.5535, 8.888, 47.5625, 8.905), (-152, -142, 200, 220),
    ['8506100', '8573375'], {-1: (-4.5, 'Underpass & Kurzdorf'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz (station building)', -14, -24), ('Bahnhofplatz East (Bus A/B/C)', 34, 6),
     ('Bahnhofplatz South (FWB 11/12 & Bus E)', -36, -96), ('Kurzdorf / Murg (NW underpass)', -54, 14, -1),
     ('Bahnhofstrasse Ost (NE underpass)', 145, 152, -0.78), ('Rheinstrasse (SW underpass)', -105, -138)],
    nds(('fwb12-sw', -44.0, -88.5), ('fwb12-ne', -7.5, -52.0)), wl(0, 121947335, area='yes', uic='8506100'),
    rt(9177297, level=0, uic='8506100'), wlw(0, 713543906, uic='8506100'), wl(0, 764430516, ref='A'), wl(0, 764609180, ref='B'),
    wl(0, 764609181, ref='C'), wl(0, 793252615, 793252616, 575232302, 121947350),
    wl(-1, 159695680, 159695674, 1073632761, 1312605191, 1312605193, 415724612, 575645279, 13885858, 575645277),
    wl(-1, 518314957, 189278468, 1148868994, 583929203, highway='footway'), wl('0;-1', 28631411), wd('0;-0.42', 159695677),
    wu('-0.47;0', 639073964), wd('-0.47;-1', 121947340), wdw('0;-0.78', 121947341), wl('-0.78', 121947344, 121947347, 121947346, 827361178),
    wd('0;-0.78', 121947339), wuw('-0.31;0', 575232299), wl(0, 141673821, step_count=None), wd('0;-1', 575645278),
    wu('-1;-0.73', 121947338), wl('-0.73', 121947343), wu('-0.73;0', 121947349), wt(575645277, step_count=None), dr(159695679, 121947345,
        121947342, 129031042, 129031040, 575645280, 594969086, 1093631288, 195203301, 195203297, 195203304, 575232303, 584024674, 584024819,
        128925858, 420094226, 827604555, 827603183, 583708189, 25370419, 583708190, 583708191, 575232274, 821452352, 1318590828, 827361177,
        312308964, 787894914, 493834006, 575243290, 575243288, 575652378, 575652377, 1464541763, 1464541764, 13885854, 1423942583,
        972817921, 972817922, 731678742), fw([6708919656, 8047868448], ['fwb12-sw', 8047868450], ['fwb12-ne', 8047868458],
        [7143081113, 6712703502], [7143081116, 6712703503], [7143081114, 11808934332], [7143081115, 10086945635], [5582561211, 8955461267]),
    wy(['fwb12-sw', 'fwb12-ne'], level=0, pt='platform', railway='platform', ref='12', train='yes', uic='8506100'),
    fd('0;-0.42', [1718034551, 1718034528], covered='yes'), ft('-0.42', [1718034528, 1718034531, 1718034534], covered='yes'),
    fd('-0.42;-1', [1718034534, 1718034555], covered='yes'), fd('0;-1', [1363824366, 1363824363, 1363824361]),
    ft('-0.78', [1363824436, 1363824435, 1363824434, 1363824428]), fu('-0.78;-0.31', [1363824428, 1363824422, 1500662453]), fu('-0.31;0',
        [1500662453, 5521300781, 1424517754, 5521300780, 5521300779, 5521300778, 5520155931, 1424517751, 5521300783, 5520155932, 5521300782,
         1424517749, 5582561211]), ft(-1, [5523218690, 1550801773]), fu('-1;0', [1550801773, 5520247200, 5520247201, 5528509210]),
    tn(-1, [5580209383, 2056761923], layer=-1), fu('-1;0', [2056761923, 5580303468, 5671940277, 5520247203], layer=-1),
    stp('-1;0', [2056761923, 2056761924, 2056761927, 2894091967], covered='yes'),
    extent_cut=[[72, -142, 200, 15], [175, 15, 200, 125], [-45, -142, 72, -106], [-152, 82, -10, 220], [-10, 150, 70, 220]],
    area_names=[(-30, -10, -1, 'Main underpass'), (138, 158, -0.78, 'East underpass')])
S('fribourg', 'Fribourg/Freiburg', (7.1498, 46.80201), (46.7975, 7.143, 46.807, 7.157), (-120, -200, 185, 260),
    ['8504100', '8504881', '8592374', '8503889', '8588352', '8511792'], {0: (0.0, 'Underpasses & Bus terminal'), 1: (5.7, 'Platforms')},
    [('Place de la Gare (main hall)', 109, 123), ('Gare routière (north-east / Tivoli)', 122, 243),
     ("Esplanade de l'Ancienne-Gare (south-east)", 56, -19, 1), ('Avenue de Beauregard / Richemond (south-west)', -38, 1, 1),
     ('Gare / Colisée (Place de la Gare south)', 106, 95)],
    rt(13393464, 13393463, uic='8504100', wheelchair='yes'), wt(193652542, uic='8504100', wheelchair='yes'), nt(11837752977, level='0;1'),
    nt(11928265694, highway=None), wl(1, 1319575853, 1337517093, 1337517090, 1337517096, 1210228309, 1095578578, 1230667679, 1171315613,
        1337391379, 1337391374, 1337391376, 1423050176, 1375625415, 1375625416), wl('1;0', 1230667682),
    wl(1, 1337517091, 1337809628, 1337391377, incline=None), wl('0;0.34', 1240217603, 1240217604, 1240217608, 1240217609),
    wl('0.34', 1339253920, 1339253919, 1339251383, 1339251382, 1339253923), wl('0.34;1', 1230667692, 1230667696, 1230667686),
    wdw('1;0.34', 1230667693), wlw('0;0.49', 1240215886), wlw('0.49', 1240215885), wlw('0.49;1', 1240215888), wl('0.49;1', 1240215884),
    wl('0;0.62', 1240215880), wl('0.62;1', 1240215882), wl('0;1', 1240215875), wdw('1;0', 1218290161, 1343579898),
    wlw(0, 1092211172, highway='footway', pt=None), wl(0, 713093981, 713093982, 713093983, 1115860469), dr(713109250, 1224471071,
        1359809735, 1359843149, 1452280779, 1285977433, 1230667681, 1285977430, 1230667687, 1230667683, 1230667684, 1423050175, 992294734,
        1426102153, 1426102155, 27487023, 27487024, 184915617, 1374344684, 156337927, 156337931, 1211666548), fu('0;1',
        [11522483926, 12371628139, 11413101052, 11413101051, 12374538586],
        [12888393906, 12388346907, 11413101065, 13084371579, 11413139271], layer=-1),
    ft(0, [13084371583, 11413101056], [13084371582, 11413101058], [6703857809, 13109281835], layer=-1, tunnel='building_passage'),
    fu('0;0.34', [11413101056, 11413101055, 11413101064], [11413101058, 11413101057, 11413101064], layer=-1, tunnel='building_passage'),
    level_height=5.7, modes_from_osm=True, extend_platforms=['2'],
    extent_cut=[[130, -200, 185, 65], [65, -200, 130, -50], [-120, 60, -15, 260]],
    area_names=[(78, 141, 0, 'North underpass'), (-4, -4, 0, 'Passage inférieur Sud'), (45, 175, 0, 'Gare routière')])
S('frick', 'Frick', (8.01262, 47.50701), (47.5015, 8.0045, 47.5125, 8.0205), (-118, -188, 110, 188),
    ['8500305', '8500583'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Platforms & Bus Hub')},
    [('Bahnhofplatz (main entrance & Bus A)', 32.6, 4.7), ('Bahnhofplatz (Platform 1 & Bus F / ramp)', 6.2, -30.1),
     ('Bahnhofplatz Ost (zebra crossing)', 47.3, -2.4), ('Bahnhofgebäude (Platform 1 north)', 36.7, 21.7)],
    nds(('p23-sw', -14.2, -17.2), ('p23-ne', 15.6, 35.6)), wlw(0, 169871621, uic='8500305'),
    rt(18110766, level=0, uic='8500305', wheelchair='yes'), wlw(-1, 385744447, 385744443, indoor='yes', tunnel='yes'),
    wd('0;-0.54', 1008213855, layer=None), wd('-0.54;-1', 385744444, layer=None), wdw('0;-1', 639076214, 385744442, layer=None),
    wd('0;-1', 385744446, layer=None), nt(983964241, highway=None, pt=None),
    nt(2980817039, bus='yes', level=0, local_ref=None, pt='platform', ref='A', uic='8500583', wheelchair='yes'),
    nt(2980817040, bus='yes', level=0, local_ref=None, pt='platform', ref='B', uic='8500583', wheelchair='yes'),
    nt(2980817041, bus='yes', level=0, local_ref=None, pt='platform', ref='C', uic='8500583', wheelchair='yes'),
    nt(2980817042, bus='yes', level=0, local_ref=None, pt='platform', ref='D', uic='8500583', wheelchair='yes'),
    nt(2980817043, bus='yes', level=0, local_ref=None, pt='platform', ref='E', uic='8500583', wheelchair='yes'),
    nt(2980817044, bus='yes', level=0, local_ref=None, pt='platform', ref='F', uic='8500583', wheelchair='yes'), w0(385744448, 179094896,
        36801029, 180835660, 285130290, 839888281, 839888282, 839888283, 839888284, 170149969, 839396133, 839396134, 839888280),
    dr(110741943, 839888279, 170150002, 170150003, 170150005, 170150006, 170150008, 170150010, 170150011, 169854981, 169854980, 169854984,
        194550242, 40506281), fw([3890817295, 'p23-sw', [-14.8, -12.2], [11.6, 34.0], 'p23-ne', 3890817302],
        ['p23-sw', [-9.9, -14.3], [16.1, 31.6], 'p23-ne'], [2980817039, 2647805119], [2980817039, 2980817036], [2980817040, 322124120],
        [2980817041, 2980817033], [2980817042, 2980811931], [2980817043, 2980811929], [2980817044, 2980811926], [1810300769, 2980817042],
        [1810300769, 2980817043], [3890817298, 1810291217, 1765422286]), ft(0,
        [1894330260, 983964241, 2980817039, 2980817040, 2980817041, 2980817042, 2980817043, 2980817044, 1810300759, 1810300769, 12214346588,
         6022353886],
        name='Bahnhofplatz'),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Aargau'],
    extent_cut=[[-118, -80, -68, 188], [-68, -20, -35, 188], [-35, 35, 5, 188], [5, 95, 45, 188], [55, -188, 110, 20], [-15, -188, 55, -75],
        [-55, -188, -15, -120], [72, 20, 110, 80], [85, 80, 110, 130]],
    area_names=[(14, 16, -1, 'Underpass')])
S('frutigen', 'Frutigen', (7.65151, 46.58859), (46.583, 7.644, 46.5945, 7.659), (-64, -264, 92, 184),
    ['8507478', '8576318'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms & Bus')},
    [('Bahnhofplatz (station building & Bus B–D)', -26.2, 18.0), ('Untere Bahnhofstrasse (Bus A)', -41.5, 39.2),
     ('Parallelstrasse (east underpass)', 76.0, -7.0, -0.29)],
    nds(('west_portal', -8.5, 6.0), ('bus-c', -25.2, 40.2)), wlw(0, 174153836, ref='1', train='yes', uic='8507478'),
    rt(8885255, pt=None, railway=None), wt(174167915, layer=None), wu('-0.58;0', 154683142, step_count='11'), wuw('-0.58;0', 154683165),
    wuw('-1;0', 477510557, layer=None), wu('-1;0', 477510558, layer=None), wu('-1;-0.29', 154683160, highway='steps'),
    wuw('-1;-0.29', 154683162), nt(1671830265, bus='yes', level=0, ref='A', uic='8576318', wheelchair='yes'),
    nt(1671830149, bus='yes', level=0, ref='B', uic='8576318', wheelchair='yes'),
    nt(1651310770, bus='yes', level=0, ref='D', uic='8576318', wheelchair='yes'),
    w0(640478964, 331900900, 294556584, 1351232204, 154683156, 1371235220, 1445236589, 1445236590), dr(848948612, 154683134, 149724296,
        1351232255, 154683153, 354042265, 1285597229, 1371236748, 1371236749, 1350971374, 354042263, 154683170, 174167890, 1445234564,
        154683151), tn(-1, [1671830120, 4708495671, 'west_portal'], indoor='yes', layer=-1), fu('-1;-0.58', ['west_portal', 1671830209]),
    ft('-0.29', [1671830114, 1671830122, 13259905989], name='Parallelstrasse'), wy([[-26.2, 35.5], 'bus-c', [-24.2, 45.0]], bus='yes',
        highway='platform', level=0, local_ref='C', name='Frutigen, Bahnhof', pt='platform', ref='C', uic='8576318'),
    ft(0, [1671830149, 6033600096], covered='yes'),
    ft(0, [12699357153, [-26.2, 23.5], 'bus-c', 1651310770, [-15.5, 60.5], [-5.0, 58.5]], covered='yes', name='Bahnhofplatz'),
    fw([1651310770, 1848976842], [1671830265, 12500991021], [12500991020, [-32.4, 39.5], 'bus-c']),
    wyh([[-42.11, -257.1], [-31.08, -191.98], [-12.61, -81.63], [15.52, 85.41], [28.13, 160.92], [33.27, 159.98], [28.68, 132.87],
         [20.15, 76.85], [16.22, 53.17], [-13.57, -123.14], [-36.21, -258.1], [-42.11, -257.1]],
        {'area': 'yes', 'level': '0', 'name': 'Frutigen', 'public_transport': 'platform',
         'railway': 'platform', 'ref': '2;3', 'shelter': 'yes', 'train': 'yes', 'uic_ref': '8507478'},
        [[[4.59, -6.52], [0.5, -30.16], [-0.83, -29.92], [-2.16, -29.7], [1.93, -6.07], [4.59, -6.52]],
         [[6.82, 7.73], [4.19, 8.15], [5.25, 14.57], [6.57, 14.36], [7.89, 14.14], [6.82, 7.73]],
         [[4.16, 7.93], [6.79, 7.51], [5.78, 1.26], [3.15, 1.68], [4.16, 7.93]]]),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Bern'], modes_from_osm=True,
    extent_cut=[[-64, 82, -22, 184], [38, 22, 92, 184], [48, -264, 92, -32], [-64, -264, -56, -42]],
    area_names=[(20.0, 2.0, -1, 'Underpass')])
S('gelterkinden', 'Gelterkinden', (7.84699, 47.465917), (47.4615, 7.8395, 47.4705, 7.8555), (-228, -72, 165, 55),
    ['8500027', '8572282'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Platforms & Bus Terminal')},
    [('Bahnhofplatz (Bus terminal & Platform 2)', 89.5, 7.7), ('Station building (Bahnhofstrasse 12)', 55.0, -14.3),
     ('Bahnhofstrasse (South stairs & forecourt)', 69.5, -15.4), ('Eiweg (North underpass exit)', 45.4, 44.5, -1.37),
     ('Bahnhofwegli (South underpass exit)', 80.1, -32.1, -1.34)],
    nds(('p2-e-entry', 89.9, 16.5), ('p2-mid', 58.0, 7.0), ('p2-w-entry', 36.9, 1.0), ('p34-stairs-bot', 57.0, 20.7),
        ('p34-ramp-bot', 48.0, 18.0)), rt(18047796, level=0, uic='8500027', wheelchair='yes'),
    wlw(0, 840220505, 840220506, 840220507, 840220508, 840220509, 840220510, uic='8572282'), wdw('0;-1', 636763386, layer=None),
    wd('0;-1', 639078273, layer=None), wdw('-1;-1.18', 636763382), wdw('-1.18;-1.37', 278178588),
    wlw('-1.37', 1254227696, 398396468, 31307639), wlw('-1.34', 785437839), wu('-1.34;0', 785437838), w0(36820839, 785437835, 785437836,
        639078271, 639078272, 642515953, 785437837, 840220498, 840220499, 840220500, 840220501, 840220502, 840220503, 840220504, 1460783211,
        1460783212), wl(0, 639078270), dr(42260542, 291975204, 636763384, 1254227697, 42260541),
    fw([334736380, [89.0, -2.0], 7840332179], [7840364991, 'p2-e-entry', 'p2-mid', 'p2-w-entry']),
    tn(-1, [2954860581, 6004278785], ['p34-stairs-bot', 2954860581], ['p34-ramp-bot', 2954860581], layer=-1),
    tn('-1;-1.34', [6004278785, 12178283131, 526999246], incline='down', layer=-1),
    wy([2954860584, 'p34-stairs-bot'], highway='steps', incline='down', level='0;-1', step_count='27'),
    fd('0;-1', [2954860580, 'p34-ramp-bot']), wy([348360182, 2133916961], highway='residential', level='-1.37', name='Eiweg'),
    ft('-1.34', [2954860557, 7341350696, 2954860560], name='Bahnhofwegli'),
    extent_cut=[[-228, -10, -68, 55], [-68, 22, 18, 55], [-115, -72, 65, -36], [102, -72, 165, -24], [88, 38, 165, 55]],
    area_names=[(57.5, 9.0, -1, 'Underpass')])
S('geneve', 'Genève', (6.1423, 46.2102), (46.2075, 6.1375, 46.214, 6.147), (-230, -175, 210, 350),
    ['8501008', '8587057'], {-1: (-3.6, 'Metro Shopping'), 0: (0.0, 'Street level'), 1: (3.4, 'Montbrillant level'), 2: (7.9, 'Platforms')},
    [('Place de Cornavin (main hall)', 31, -13), ('Aile Ouest (Rue de Montbrillant)', -66, 11),
     ('Montbrillant (passages under the tracks)', -3, 92, 1), ('Rue du Mont-Blanc (Metro Shopping)', 87, -105)],
    nds(('H corner', -35.0, -58.1)), dr(1264828952, 82683746),
    wy(['H corner', 11750585099, 11750585100, 11750585101, 11750585102, 11750585113, 11750585112, 5910919373, 5910919222, 5910919218,
         11750585103, 5910919219, 11750585104, 5910919220, 11750585105, 5910919221, 11750585106, 11750585107, 5910919343, 5910919341,
         11750585108, 11750585109, 11750585110, 11750585111, 'H corner'],
        area='yes', covered='yes', highway='platform', local_ref='H', name='Gare Cornavin', pt='platform', railway='platform', ref='H',
        tram='yes'), wy([769087109, 769087110, 5910919363], highway='steps', incline='up', step_count='14'),
    level_height=3.5, layers=LAYERS_3, modes_from_osm=True, extent_cut=[[-230, 240, 90, 350]], ground=[[-33.4, -75.7, 0]])
S('giubiasco', 'Giubiasco', (9.00367, 46.17412), (46.17, 8.9985, 46.1775, 9.0085), (-188, -192, 168, 148),
    ['8505214', '8582990'], {-1: (-3.7, 'Underpass'), 0: (0.0, 'Platforms, Forecourt & Bus')},
    [('Viale Stazione (underpass canopy)', 28.0, -19.3), ('Viale Stazione (station building)', 2.3, -43.4),
     ('Viale Stazione (south-west bus bay & Platform 1)', -17.0, -81.4), ('Via Moderna (north-west underpass)', -39.0, 4.5),
     ('Via Linoleum (north-east bus bay)', 52.8, -11.5)],
    nds(('se_stair_top', 14.1, -30.9), ('p23_portal', -6.42, -11.25), ('p45_portal', -16.54, -0.28), ('bus_ne_mid', 79.6, 13.7),
        ('st_bldg_door', 2.3, -43.4)), wlw(0, 414835485, uic='8505214'), rt(7596917, 7596918, level=0, uic='8505214', wheelchair='yes'),
    wlw(-1, 140679713), wuw('-0.28;0', 1188928514), wu('-1;0', 414835476, 526818708, 526818701), wdw('0;-1', 140679719), w0(526818699,
        325063794, 1225423094, 1188917124, 1188917121, 1188917122, 1188917123, 36072800, 1513091100, 140679682, 1513091097, 1513091101,
        1513091102), wlw(0, 140679678, 140679679, oneway=None), wlw(0, 1225423092, 1225423093, uic='8582990'), dr(1188914731, 636022944,
        140679706, 744374313, 414835480, 414835477, 31729109, 363024541, 140679683, 217885781, 217885782, 454696034, 34748746, 34832455,
        102326270), ft(-1, [1540727745, 5122267572, 5122267569], tunnel='building_passage'), stp('-1;0', [5122267569, 'se_stair_top']),
    fw([6966815028, 6966815027, 6966815026, 'se_stair_top', 6966815025], [10848435496, 11364098045, 11881216560],
        [11364098044, 10848435487], [1540727121, 11881216561], [10848435489, 'st_bldg_door', 6966815026]),
    fu('-1;-0.28', [5122267569, 5122267570, 5122267571], tunnel='building_passage'),
    tn('-1;-0.67', [4159733209, 'p23_portal'], incline='up'), fu('-0.67;0', ['p23_portal', 4159733206]),
    tn('-1;-0.66', [4159733211, 'p45_portal'], incline='up'), fu('-0.66;0', ['p45_portal', 4159733208]),
    ft(0, [421425851, [69.8, 10.1], 'bus_ne_mid'], name='Via Linoleum'), wy([[74.0, 9.0], 'bus_ne_mid', [85.0, 18.4]], bus='yes',
        highway='platform', level=0, name='Giubiasco, Stazione', pt='platform', uic='8582990'),
    extent_cut=[[-188, 25, -45, 148], [-188, -50, -90, 25], [-45, 50, 15, 148], [-70, -192, 168, -110], [15, -110, 168, -42],
        [92, -42, 168, 20]],
    area_names=[(-3.0, 1.0, -1, 'Central underpass')],
    stop_names=[[-25.3, -82.5, 'Giubiasco, Stazione (south-west bay)', 'bus'], [37.9, -18.3, 'Giubiasco, Stazione (Viale Stazione)', 'bus'],
        [79.6, 13.7, 'Giubiasco, Stazione (Via Linoleum)', 'bus']])
S('glarus', 'Glarus', (9.071765, 47.03988), (47.0384, 9.0695, 47.0413, 9.074), (-66, -88, 44, 88),
    ['8503230', '8573902'], {-1: (-4.5, 'Main underpass'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Station building / Bahnhofplatz (west)', -29.7, -15.6), ('Bus terminal (Im Volksgarten)', -29.2, -36.2),
     ('Schweizerhofstrasse (town centre)', -62.4, 9.8), ('Bahnhofstrasse North / Migros', -42.1, 35.9),
     ('Zaun / Linth (east underpass)', 23.6, 44.9)],
    mvs((5256730102, -3.4, -20.6), (5256730095, 6.0, -18.1)), nds(('bus-mid', -17.4, -42.8), ('bus-south', -16.7, -50.6)),
    wlw(0, 168541620, 168248932, uic='8503230'), wdw('0;-1', 543789558, 543789552, 1084454247), wu('-1;0', 543789559),
    wd('0;-1', 543789551, 1084454248), wlw(0, 167459065, bus='yes', name='Glarus, Bahnhof', uic='8573902'), w0(543789548, 543789549,
        543789550, 543903042, 619428685, 1083802812, 1225152407, 1225152408, 1225152388, 1225152405, 1272488782, 1272488783, 1272488784,
        1272488787, 1272488790, 5087815, 543789561, 167459103, 1083802810, 1272461724, 1272461730), dr(1225152406, 639082954, 639082955,
        639082957, 639082958, 639082959, 639082960, 639082961, 1272488785, 1272488786, 1272488788, 1272488789, 642520909, 665368735,
        619802248, 168543024, 910524608, 5087824), wy([[-10.0, -44.2], 'bus-mid', [-24.0, -41.5]],
        [[-9.0, -52.2], 'bus-south', [-22.5, -49.5]], bus='yes', highway='platform', level=0, name='Glarus, Bahnhof', pt='platform',
        uic='8573902'), fw([984734069, 'bus-mid', 'bus-south'], [1788539935, 984734069], [35844294, [-24.0, -41.5]],
        [[-10.0, -44.2], [-9.0, -52.2]], [11816256795, 11816256793, 7578742808], [11816256793, 1799081478]),
    modes_from_osm=True, extent_cut=[[-66, 52, -32, 88], [-66, -88, -32, -45], [28, -88, 44, 20]],
    area_names=[(-5.0, 23.0, -1, 'Main underpass')],
    stop_names=[[-21.0, -29.0, 'Glarus, Bahnhof (north bay)', 'bus'], [-25.0, -40.5, 'Glarus, Bahnhof (middle bay)', 'bus'],
        [-16.0, -56.0, 'Glarus, Bahnhof (south bay)', 'bus']])
S('glattfelden', 'Glattfelden', (8.52394, 47.5489), (47.5445, 8.517, 47.554, 8.5305), (-48, -158, 52, 160),
    ['8503401', '8575955'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Stationsstrasse (bus stop)', 21.5, -6.6), ('Stationsstrasse (east stairs)', 28.7, 37.0),
     ('Stationsweg (west underpass)', -8.8, 31.0, -1)],
    wl(-1, 120829623, 1428953333, 26561023), wd('-1;0', 639089001, 639089002), wd('-1;-0.79', 26561022), wd('-0.79;0', 26561021, 743320107),
    wl(0, 11164928, 120829625, 896535033, 718934225),
    dr(97597437, 1232164481, 1232164484, 1232164485, 286053304, 1166303634, 720969537, 38478092),
    fw([6750399077, 10316207495], [6750399076, 10316207494]), fu('-1;-0.92', [1126934282, 10848240072]),
    fu('-0.92;-0.36', [10848240072, 99407995, 291165977, 99407996]),
    extent_cut=[[-48, -60, -18, 160], [-48, -158, -44, -60]], spots=[(6.8, -88.2, -0.8), (18.7, 126.3, 0.7)],
    ground=[[24.8, -20.2, 0], [27.3, -6.7, 0], [34.9, 37.8, 0]])
S('goeschenen', 'Göschenen', (8.58865, 46.66564), (46.661, 8.582, 46.6705, 8.5955), (-52, -230, 74, 168),
    ['8505119', '8573106'], {-1: (-4.0, 'Underpasses'), 0: (0.0, 'Platforms (SBB & MGB) & Bus')},
    [('Bahnhofplatz / Station hall', -3.5, 5.7), ('Bus terminal (Göschenen, Bahnhof)', -19.6, 35.1),
     ('Bahnhofplatz North (MGB crossing)', 7.0, 75.7)],
    nds(('bus-a-n', -34.5, 29.0), ('bus-a-s', -29.0, 22.8), ('bus-b-mid', -13.5, 53.2)),
    wl(0, 459234334, ref='1', train='yes', uic='8505119', wheelchair='limited'),
    rt(9950268, level=0, ref='2;3', train='yes', uic='8505119', wheelchair='limited'),
    wlw(0, 1195290966, ref='11', train='yes', uic='8505119'), wl(0, 200280224, ref='12', train='yes', uic='8505119', wheelchair='limited'),
    wl(0, 1195290967, ref='13', train='yes', uic='8505119', wheelchair='limited'), wl(-1, 459234338, 459234340, indoor='yes', tunnel='yes'),
    wd('0;-1', 459234335, 459234336, 459234337, 459234339, 459234341, 459234342, 636000309, layer=None),
    wlw(0, 1279997855, indoor='yes', layer=None, tunnel='building_passage'), wlw(0, 1071196264, indoor='yes'), nt(9830411978, level=-1),
    nt(9830411992, level=0), wlw(0, 905333199, foot='yes', highway='living_street'), w0(1071196265, 1195290978, 1195290979, 1195290980,
        1195290981, 461362024, 642523704, 70573584, 828484364, 828484365, 26825649, 24545861), dr(24545876, 699237386, 699237387, 629232085,
        629232086, 629232087, 629232088, 323062083, 488209838, 828484363, 1246962627, 1246962631, 1265568248, 1311462344, 459234343,
        459234344), wy(['bus-a-n', 'bus-a-s'], bus='yes', highway='platform', level=0, local_ref='A', name='Göschenen, Bahnhof',
        pt='platform', ref='A', uic='8573106'), fw([7734075682, 'bus-a-n', 'bus-a-s', 4805458354], [4805458356, 'bus-b-mid', 11260100489]),
    wy([4805458356, 'bus-b-mid', 11260100489], bus='yes', highway='platform', level=0, local_ref='B', name='Göschenen, Bahnhof',
        pt='platform', ref='B', uic='8573106'),
    modes_from_osm=True, extent_cut=[[-52, -230, -20, -25], [38, -230, 74, -85], [-52, 85, 8, 168], [8, 100, 32, 168]],
    area_names=[(32.0, 69.5, -1, 'North underpass'), (8.5, -55.0, -1, 'South underpass')])
S('gossau-sg', 'Gossau SG', (9.25366, 47.4115), (47.4065, 9.2455, 47.4165, 9.2625), (-190, -74, 255, 78),
    ['8506210', '8573945'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building & north underpass)', -18, 52), ('Bahnhofplatz Bus Terminal (8573945)', -15, 61),
     ('Bahnhof Süd (south underpass)', -8, -60), ('Stadtbühlstrasse West (platform 1)', -79, 59), ('P+Rail Mitte', 13, -4)],
    nds(('bus-e-w', -18.5, 53.9), ('bus-e-e', -11.0, 54.2), ('p34-portal', -0.42, 15.32), ('p1112-portal', -16.86, -25.95)),
    wlw(0, 120403348, 120403350, 120403349, uic='8506210'),
    wlw(0, 1292383844, area='yes', bus='yes', highway='platform', name='Gossau SG, Bahnhof', railway=None, tram=None, uic='8573945'),
    wd('0;-0.5', 637113780), wdw('0;-0.33', 1216426485), wlw('-0.33', 1366610630), wd('0;-0.33', 642527399), wdw('-0.33;-0.5', 727810351),
    wlw('-0.5', 1366610629, 1366610628), wdw('-0.5;-1', 120403356), wu('-0.5;0', 637113778), wl(0, 637113779, 422282801, 88374369,
        591817370, 591817371, 642527383, 642527390, 642527402, 642527403, 1052236040, 1052236041, 1315709336, 1315709340, 1485658018,
        1004338596, 1004338597, 1004338601, 1004338602, 1004338603, 1004338604, 1004339647, 454533670, 1485665060, 1485665062, 1331405676,
        26573549, 87759067), wdw('0;-1', 454533669), wd('0;-1', 88374373), dr(1472988846, 591817372, 1366610626, 120403353, 637113781,
        637113782, 637113783, 637113784, 637113785, 637113786, 637113776, 637113770), fw([11252295997, 11980948538],
        [11980948529, 503989378], [11980948530, 13620011290], [1026505290, [-14.9, 65.1]], [11980948527, 8117832293],
        [5649530383, 'bus-e-w'], [9518194955, 'bus-e-e'],
        [12656676074, [24.0, 13.0], [11.0, 12.8], [-2.0, 12.2], [-10.0, 12.0], 1350138902],
        [12656676075, [-37.0, -23.0], [-25.0, -22.5], [-15.0, -22.2], [-6.0, -22.0], 11252295997]),
    wy(['bus-e-w', [-12.81, 54.16], 'bus-e-e'], bus='yes', highway='platform', level=0, name='Gossau SG, Bahnhof', pt='platform', ref='E',
        uic='8573945'), tn('-0.5;-1', [12656676082, 6006884607, 12656767584], incline='down'),
    tn(-1, [12656767584, 1350138695, 12656767586, 4510835340, 1026505214]), fd('0;-0.75', [12656676074, 'p34-portal']),
    tn('-0.75;-1', ['p34-portal', 12656767585], incline='down', indoor='yes'),
    tn('-1;-0.75', [1350138324, 'p1112-portal'], incline='up', indoor='yes'), fu('-0.75;0', ['p1112-portal', 12656676075]),
    extent_cut=[[-190, 58, -64, 78], [72, 42, 255, 78], [-190, -74, -95, -18], [-190, -74, -30, -40], [62, -74, 255, -2],
        [18, -74, 62, -40]],
    area_names=[(-9, -10, -1, 'Underpass')])
S('grenchen-nord', 'Grenchen Nord', (7.38953, 47.19184), (47.188, 7.3855, 47.1955, 7.394), (-115, -222, 132, 222),
    ['8500159', '8577943'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Platforms & Nordbahnhofstrasse')},
    [('Nordbahnhofstrasse (station forecourt & bus)', 39.8, -2.4), ('Station building & Platform 1 lift', 21.8, -1.4),
     ('Simplonstrasse (west underpass ramp)', -52.3, 20.4, -0.39), ('Simplonstrasse North (west underpass stairs)', -29.3, 43.3, -0.19)],
    nds(('bus-s', 44.1, -7.0), ('bus-n', 38.1, 21.7)), wlw(0, 161586164, train='yes', uic='8500159'),
    rt(8188570, level=0, train='yes', uic='8500159', wheelchair='yes'), wt(577545452, 577545453, building=None),
    wlw(-1, 577545460, 577545457, 1289062539), wu('-1;0', 577545455, 577545451), wuw('-1;-0.75', 577545458), wuw('-0.75;0', 577545456),
    nt(12157691813, layer=None, level='-1;0', wheelchair='yes'), wuw('-1;-0.39', 577545454), wlw('-0.39', 1289062543, 1179835566),
    wu('-1;-0.19', 577545459), wlw('-0.19', 1289062542), w0(1153501225, 1481620592, 1480909553, 1289062523, 849687823, 1153501230),
    dr(1160697190, 577539155, 1153501218, 1289062524, 1289062525, 1289062528, 1289062529, 1289062530, 1289062531, 1289062532, 1289062526,
        1289062527, 31545422, 638233842, 638233843, 638233844, 638233845, 638233846, 1289062538, 48348022, 48348008, 48348021, 951254441,
        1221636356, 1276571736, 1276571742, 48343440, 577539153, 1160697191, 1208078648, 48682448),
    tn(-1, [12157691813, 5536424836], indoor='yes'), ft(0, [12157691813, [14.2, -3.5], [21.0, -6.5], 11953362862], covered='yes'),
    wy([4663127249, 309237872], highway='residential', incline='up', level='-0.39;-0.19', name='Simplonstrasse'),
    ft('-0.19', [309237872, 618113032]), wy([[42.8, -3.5], 'bus-s', [46.0, -11.5]], [[37.0, 16.5], 'bus-n', [39.5, 26.0]], bus='yes',
        highway='platform', level=0, name='Grenchen Nord, Bahnhof', pt='platform', uic='8577943'),
    fw(['bus-s', 614139017], ['bus-n', 614148755]),
    extent_cut=[[-115, 52, -32, 222], [-115, 132, 28, 222], [62, -222, 132, -32], [0, -222, 132, -110], [-115, -75, -62, 10],
        [68, 25, 132, 95]],
    area_names=[(-10, 16, -1, 'Underpass')])
S('grenchen-sued', 'Grenchen Süd', (7.39977, 47.18896), (47.1835, 7.3915, 47.1945, 7.408), (-210, -70, 182, 92),
    ['8500202', '8577914'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Platforms, Bahnhofstrasse & Bus')},
    [('Bahnhofstrasse (station building & lift)', -102.3, -2.2), ('Bus terminal (Bays A & B)', -89.5, 13.8),
     ('Bahnhofstrasse East (Bays C & D)', -63.2, 9.6), ('Riedernstrasse (south underpass)', -85.4, -39.6)],
    nds(('p23_ramp_portal', -85.45, -29.03)), wlw(0, 140049148, train='yes', uic='8500202'),
    rt(14034317, level=0, train='yes', uic='8500202', wheelchair='yes'), wlw(0, 1273538458, bus='yes', ref='A', uic='8577914'),
    wlw(0, 1276572002, bus='yes', ref='B', uic='8577914'), wlw(0, 1315662496, bus='yes', ref='C', uic='8577914'),
    wlw(0, 1316736497, bus='yes', ref='D', uic='8577914'), w0(636894916, 636894908, 1315662485, 1315662487, 1315662488, 1315662489,
        1315662491, 642529847, 1207477762, 1276572012, 1276572013, 1315662492, 1273538413, 1273538414, 1273538415, 1221160257, 1221160258,
        1222358619, 1222358628, 1273538450, 1276571999, 1276572000, 1276572004, 1276572005, 1276572221, 1283725477, 1283725478, 1298821949,
        1298822486, 1315662483, 1315662484, 1316736496, 1382110551, 1382110552, 1388930026, 1332071287, 1221160334, 1221160335, 1221636467,
        1221636468, 1285294453, 1285339180, 1285294471, 48491251, 1220644271, 1221636448),
    wlw(-1, 1315662490, 636894910, 1221160337, 636894914, 1207477761), nt(11188217419, level='-1;0', wheelchair='yes'),
    wd('0;-1', 1221160414, 636894909, 1221160336), wdw('0;-1', 636894912), wlw(0, 1221160409, highway='footway', incline=None),
    wl(0, 1221160412), wlw(0, 1221160410, 1221160411, 1221160413, 1276572220, 1222358626, 1276571983, step_count=None),
    wlw(0, 1382110545, 1382110546, highway='footway'), dr(636894907, 1221636447, 1316736495, 1510914534, 1221160391, 1221160393),
    fd('0;-0.77', [6005195245, 'p23_ramp_portal']), tn('-0.77;-1', ['p23_ramp_portal', 6005195246], incline='down', indoor='yes'),
    modes_from_osm=True, extent_cut=[[-210, 16, -124, 92], [-48, 52, 182, 92], [-48, -70, 182, -32], [40, -32, 182, -6]],
    area_names=[(-95, -24, -1, 'Underpass')])
S('grueenfeld', 'Grüenfeld', (8.68736, 47.19831), (47.19551, 8.68336, 47.20111, 8.69136), (-58, -32, 112, 62),
    ['8503293'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Frohbergstrasse / Eselweidweg', 36.1, 24.1), ('Eselweidweg (north)', 33.2, 43.2, -0.18),
     ('Frohbergstrasse (south-west)', -46.4, -0.2, 0.25), ('Frohbergstrasse (north-east)', 98.1, 53.5, -0.35),
     ('Reesstrasse / Reesweg (south-east stairs)', 46.8, 8.5)],
    wd('-1;0', 816252287), wl(-1, 25767963), wu('-1;0', 25767962), wl(0, 25767904, highway='footway', name='Reesweg'),
    dr(19979504, 45135935, 34905506, 54685004, 151665323, 151665321, 151665322, 525030549, 525030550),
    wy([1062582699, 210359178, 1645046245, 210359179, 7623385889, 1645046244, 7623385888, 7623385887, 7623385886, 210359180],
        highway='residential', name='Frohbergstrasse', sidewalk='right'), ft(None, [210359178, 1016563155], name='Eselweidweg'),
    wy([281042633, 281041932], highway='residential', level=0, name='Reesstrasse'),
    spots=[(98.1, 53.5, -1.7), (36.1, 24.1, -0.5), (2.8, 9.2, 0.3), (-46.4, -0.2, 1.4), (33.2, 43.2, -1.2)])
S('hardbruecke', 'Zürich Hardbrücke', (8.51727, 47.38518), (47.3815, 8.511, 47.389, 8.5235), (-175, -80, 180, 100),
    ['8503020', '8591060'], {-1: (-4.9, 'Underpasses'), 0: (0.0, 'Street level'), 1: (11.0, 'Hardbrücke')},
    [('Hardbrücke (tram and bus stops)', -8, 5, 1), ('Gleisbogen (north side)', -2, 44), ('Gleisbogen (west underpass)', -71, 68)],
    wl(0, 47122091, 15460894, 47122090, 1372093264, 1372093265, 107104786, 107104796, 107104798, 107104804, 292828495, 292828496, 715720642,
        292675095, 292675096), nt(29542844, 1231420433, 1231420529, 1231420440, level=0), wl('0;2', 107104805, 107104787),
    nt(2963891029, level='-1;0;2'), nt(2963891540, level='0;2'), wl(1, 1245020611, 1245020616, 1245020621, 1245020624),
    nt(7732431358, 7732431388, level=2), wl('-0.6', 107104808, 1273810883, 1273810884), wl('-1;-0.6', 1273810881),
    wl('-0.6;0', 107104794, 107104801), wl('-0.6;-0.35', 1273810890), wl('-0.35', 1273810885, 1273810886),
    wl('-0.35;0', 30582600, 107104807), wl('-0.8;0', 1273810874, 1273810873), wl('-0.8', 1273810879, 1273810877),
    wl('-1;-0.8', 1273810880, 1273810875), wl('-0.5;0', 292827791), wl('-1;-0.5', 493863144), nt(2963882031, level='-1;0'),
    dr(493863146, 292675125, 292675118, 292827936), tn('-0.5', [4857319781, 12598615895, 2962159356]),
    level_height=4.0, layers=LAYERS_3, level_map={'1': '0.5', '2': '1'},
    area_names=[(-10, 15, -1, 'Underpass'), (-84, 50, -1, 'West underpass')])
S('hedingen', 'Hedingen', (8.44549, 47.29909), (47.2956, 8.4403, 47.3026, 8.4507), (-120, -142, 120, 138),
    ['8502223'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (station building)', 35.5, -18.7), ('Unterdorfstrasse (west underpass)', 1.7, -27.3, -1),
     ('Zwillikerstrasse (south-east crossing)', 100.6, -111.6), ('Breitenweg (north-west)', -72.6, 109.3)],
    wl(-1, 266019699, 813369805), wd('-1;0', 639089023, 639089024, 266019701, 266019702), wl('-0.9', 266019696, 266019698),
    wu('-0.9;0', 266019695), wd('-0.9;0', 639089019, 639089022, 266019687), wl(0, 639089018, 639089021, 266019692, 266019694, incline=None),
    wl('-0.7', 147699903), wu('-0.7;-0.55', 147699902), wl('-0.55', 147699899), wu('-0.55;0', 575675973, 575675974),
    ft(None, [6048644262, 1319198383]),
    extent_cut=[[15, 50, 120, 138], [80, -25, 120, 50], [-120, -142, -55, 80], [-55, -142, -15, -60]],
    spots=[(-20.9, -2.4, -5.0), (-46.2, -23.8, -6.8), (-5.0, -94.0, -5.9), (11.7, -84.4, -5.3), (94.6, -135.7, -0.6)])
S('henggart', 'Henggart', (8.68465, 47.56536), (47.5618, 8.6794, 47.569, 8.6899), (-58, -184, 64, 140),
    ['8506046', '8573701'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus station (Henggart, Bahnhof)', 24.3, -152.7), ('Oberwilerstrasse (west)', 0.1, -140.6), ('Oberwilerstrasse (east)', 50.7, -132.8),
     ('Alte Andelfingerstrasse (north)', -26.8, 134.6)],
    wd('-0.70;0', 620327155), wu('-1;-0.70', 639096848), wd('-0.70;0', 620327154, step_count='19'),
    wu('-1;-0.70', 639096846, step_count='8'), wu('-0.63;0', 639096850, 639096845), dr(620327156, 639096847, 639096849, 639096844,
        297070976, 1524233008, 13872122, 13872129, 13872098, 40005922, 40005839, 40005871, 47296281),
    tn(-1, [6022536671, 6022536666], layer=-1), fd('-0.63;0', [6022536670, 6022536673], [7125152822, 6022536664]),
    fw([5001676578, 6022536674], [6022536662, 7125152822]), ft('-0.63', [6022536673, 6022536672], [6022536664, 6022536665]),
    fd('-1;-0.63', [6022536672, 6048797796, 6022536671], [6022536665, 6048797798, 6022536666]),
    ft(None, [12707918667, 6443218851, 1315208607]))
S('herrliberg', 'Herrliberg-Feldmeilen', (8.613015, 47.2818), (47.2786, 8.6084, 47.285, 8.6178), (-115, -125, 115, 130),
    ['8503103', '8588011', '8590647', '8595723'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level'), 1: (7.1, 'Footbridge')},
    [('Bus stops (Bahnhof)', -28, -13), ('Bus stop Bahnhof West', -95, 85.5, -1), ('Bus stop Bahnhof Ost', -65, 100, 0.27),
     ('Footbridge (hillside)', 23.2, 9.2, 1), ('Cycle path (hillside)', -13.2, 31.4, 0.77)],
    wl('-0.9', 115600238), wl('-0.9;0', 115600228, 628267838, 115600239), wl('0;1', 115600243), wl(1, 115600242), wu('-1;-0.88', 177896878),
    wl(-1, 1482305999), wd('-0.69;0', 115600226), wd('-0.97;-0.69', 115600208), wl('-0.88', 115600223), wl('-0.88;0.2', 115600231),
    wd('-0.92;0.11', 115600224), wd('0.11;0.77', 115600207), wl('0.32', 1465616729), dr(601350998), ft('0.32', [13442554993, 11565612801]),
    level_height=4.0,
    extent_cut=[[-115, -125, -50, 15], [-115, 15, -70, 40], [-115, 40, -90, 72], [-50, -125, 30, -25], [-50, 70, 115, 130],
        [-10, 20, 115, 70], [25, -15, 60, 20], [60, -50, 115, 40], [90, -85, 115, -50]],
    spots=[(-55.6, 24.6, -0.8), (-59.5, 30.5, -1.2), (-66.1, 41.0, -2.0), (-82.0, 67.7, -3.5), (-88.2, 77.2, -4.5), (-92.1, 82.7, -4.8),
        (-95.0, 85.5, -5.2), (-99.3, 81.6, -5.6), (-57.9, 93.7, 2.5), (-65.0, 100.0, 2.1), (-71.7, 109.6, 1.7), (-81.2, 111.8, 1.3),
        (-13.2, 31.4, 5.5), (23.2, 9.2, 7.6)])
S('herzogenbuchsee', 'Herzogenbuchsee', (7.70073, 47.1878), (47.1823, 7.6927, 47.1933, 7.7087), (-62, -188, 138, 158),
    ['8508008', '8576917'], {-1: (-5.1, 'Underpass'), 0: (0.0, 'Platforms, Lagerstrasse & Bus')},
    [('Lagerstrasse (east entrance & Bus A/G)', 40.2, 49.8), ('Bahnhofstrasse (Bus B–E)', 55.9, 20.0),
     ('Bitziusstrasse (Bus F)', 116.3, 102.5), ('Güterstrasse (west underpass entrance)', -47.9, 62.7)],
    nds(('bus_a_sw', 44.0, 64.1), ('bus_g_sw', 44.8, 71.9), ('east_ramp_top', 37.75, 54.84), ('west_ramp_top', -46.54, 62.4)),
    wlw(0, 159535378, ref='1', train='yes', uic='8508008'), rt(10983146, level=0, ref='2;3', train='yes', uic='8508008', wheelchair='yes'),
    wlw(-1, 1339542424, 1339542411, 1339542413, 1339542414, 1339542417, 1339542419, 1339542420, 1339542423, indoor='yes', tunnel='yes'),
    nt(12390676281, 12390676285, 12390676297, level='0;-1', wheelchair='yes'), wu('-1;0', 1312827893, 1339542422, layer=None),
    wd('0;-1', 637104879, layer=None), wdw('0;-0.46', 1339542410), wdw('-0.46;-1', 1339542412, layer=None),
    nt(11736539158, highway=None, local_ref=None, pt=None),
    nt(11736539157, bus='yes', level=0, local_ref=None, ref='B', uic='8576917', wheelchair='yes'),
    nt(11736539153, bus='yes', level=0, local_ref=None, ref='C', uic='8576917', wheelchair='yes'),
    nt(11736539155, bus='yes', level=0, local_ref=None, ref='D', uic='8576917', wheelchair='yes'),
    nt(11736539156, bus='yes', level=0, local_ref=None, ref='E', uic='8576917', wheelchair='yes'),
    nt(11736539154, bus='yes', level=0, local_ref=None, ref='F', uic='8576917', wheelchair='yes'),
    wlw(0, 1483436213, highway='footway', incline=None, step_count=None), wl(0, 637104874), w0(1033707662, 1033707663, 1033708088,
        1033707850, 1033707851, 1177680957, 1482259045, 1482259046, 1450744462, 1450744463, 642556754, 1339542425, 1482259040, 1482259043,
        1554613496, 49971996, 120932054, 1435021440, 1433717859, 1263186853, 1466260509, 1466260511, 8871321, 1293472614, 1293472613,
        10255778, 98641967, 23998546), dr(1339542415, 1339542416, 1339542421, 1339542418, 1433717858, 49972373, 49972375, 204961767,
        10255790, 10351629, 10351630, 10255780, 330941069, 330941070, 330941071, 330941072, 330941073, 798784711, 1483436214),
    ft(0, [14143120235, 12390676285, 'bus_a_sw'], covered='yes'), fd('0;-1',
        [12390676288, 'east_ramp_top', 12390676289, 12390676290, 12390676291, 12390676292, 12390676293],
        [12390676299, 'west_ramp_top', 12390676300, 12390979801, 12390979802, 12390676294, 12390676295]),
    fw([85327557, 12390676288, 'bus_a_sw', 'bus_g_sw', 13176511127, 9515660514]),
    extent_cut=[[-62, -188, -44, 42], [-62, 86, -24, 158], [46, -188, 138, -22], [130, 26, 138, 92], [68, 118, 138, 158]],
    area_names=[(6, 56, -1, 'Underpass')])
S('horgen', 'Horgen', (8.59669, 47.2617), (47.2588, 8.5924, 47.2646, 8.6009), (-170, -92, 165, 45),
    ['8503204', '8503855'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level'), 1: (6.8, 'Footbridge')},
    [('Bus station (Bahnhofstrasse)', -50, -18), ('Bahnhofstrasse (underpass)', 38.8, -38.2, -0.15), ('Lake side (underpass)', 58, 3.2),
     ('Seegartenstrasse (west underpass)', -123, 41.6, -0.13), ('Bahnhofstrasse (footbridge lift)', 71, -61),
     ('Lake side (footbridge lift)', 91, -8), ('Piazza (footbridge)', 60, -87, 1)],
    wl(-1, 17501481, 642564616), wl('-0.8', 68537245, 642564634, 1235575725), wl('0;-0.8', 68537491, 119806476, 293130182, 642564643),
    wt(290608265, 17501476, 124902901, level=None),
    level_height=4.0, area_names=[(48, -20, -1, 'Underpass'), (-97, 12, -0.8, 'West underpass')],
    spots=[(-123, 41.6, -1.1), (30, -40, -0.7), (0, -30, -0.5), (53.9, -53.7, -1.0)],
    ground=[[-50, -18, 0], [-80, -12, 0], [71.2, -61.4, 0]])
S('horgen-oberdorf', 'Horgen Oberdorf', (8.5895, 47.2588), (47.2555, 8.5852, 47.2619, 8.5945), (-160, -90, 95, 165),
    ['8502208', '8573554'], {-1: (-3.95, 'Underpass'), 0: (0.0, 'Street level'), 1: (7.4, 'Footbridge')},
    [('Station building (Oberdorfstrasse)', 39.4, -6.2), ('Oberdorfstrasse (footbridge)', -10.1, 31.3),
     ('Fabrikgasse (footbridge)', -69.4, -1.5, 1.04), ('Dammstrasse', -46.1, 26.9)],
    wd('-1;0', 111842098, 111842101, 128416242), wl(-1, 111842100), wl(1, 1365395627, 1572452222, 1319609716), wd('0;1', 1319609713),
    wu('0;1', 1319609715, 1365561502), nt(12644129264, 14325424411, level='0;1'), wl(0, 1365561503, 1573750224),
    wt(404089478, 111842099, 111842102, highway='footway'), wt(1572452221, ref='1;2'), fw([14325424411, [-33.7, 28.9]]),
    level_height=4.0,
    extent_cut=[[-160, -90, -95, 74], [-95, -90, -72, 45], [-72, -90, -15, -15], [-15, -90, 20, -50], [-100, 135, 95, 165],
        [-70, 110, -40, 135], [-40, 85, 95, 135], [0, 45, 95, 85], [15, 35, 95, 45], [40, 10, 95, 35], [75, -30, 95, 10]],
    spots=[(-69.4, -1.5, 8.1), (-143.1, 130.5, -0.5), (-55.2, 101.4, -4.8), (-30.5, 74.0, -2.3), (-18.2, 60.3, -1.1), (71.0, -29.8, -1.1),
        (53.3, -29.0, -0.3), (58.9, -40.3, -0.2), (79.0, -55.0, -0.2)])
S('huentwangen-wil', 'Hüntwangen-Wil', (8.51411, 47.58261), (47.579, 8.5085, 47.586, 8.5195), (-108, -190, 80, 150),
    ['8503403', '8576290'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Signalstrasse, bays A–C)', -48.1, -130.0, -0.43), ('Bahnhofstrasse (west stairs)', -84.8, -88.3, -0.09),
     ('Bahnhofstrasse (west ramp)', -87.3, -133.3, -0.09), ('Signalstrasse (east)', -16.6, -129.1, -0.47)],
    wl(-1, 300510099), wd('-0.74;0', 639096882), wd('-1;-0.74', 790982216), wl(0, 642568747, 642568748),
    wd('-1;-0.09', 639096883, 639096884),
    wl('-0.43', 790982213, 790982214, 790982215, 1218961492, 722282483, 722282485, 722282486, 1021479226),
    dr(790982217, 234105251, 974236742, 974236744, 974236756, 234105252), fd('-1;-0.43', [3045830497, 7394434929]),
    ft(-1, [7394434929, 3045830498]),
    extent_cut=[[35, -190, 80, -30], [-108, 35, -15, 150]],
    spots=[(-15.0, -126.0, -2.0), (22.7, -142.5, -1.9), (-56.0, -162.0, -1.6), (-84.8, -88.3, -1.0), (-99.3, -126.7, -0.9),
        (-87.3, -133.3, -0.6)])
S('illnau', 'Illnau', (8.7226, 47.40882), (47.4053, 8.7174, 47.4123, 8.7278), (-75, -168, 72, 200),
    ['8503303', '8575927'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Illnau, Bahnhof)', 24.9, -44.8), ('Stationsstrasse (south, underpass ramp)', 35.4, -79.0, -0.65),
     ('Effretikerstrasse (north crossing)', -36.3, 149.6), ('Stationsstrasse (south stairs)', 55.3, -153.1, -1.39)],
    wl(-1, 348034531, 348034543), wd('-1;0', 348034520, 348034536), wd('-1;-0.52', 348034547), wu('-1;-0.65', 744314223),
    wl('-0.65', 348034550), wu('-0.65;0', 893899717), wu('-1.39;0', 323016013), dr(744314220, 119925692), ft(None, [3542619295, 6680149243],
        [6680149242, 6680149244, 1347451451, 6970423742, 1347451666, 6970423741, 1347451524, 1347451485, 1347451333, 1347451515],
        [6048888582, 13595395238]),
    level_height=4.0, extent_cut=[[-75, -168, -10, -25], [-75, -25, -35, 110], [-75, 105, -55, 130], [45, 5, 72, 200], [50, -55, 72, 5]],
    spots=[(-16.9, 104.8, -0.7), (7.9, 45.3, -1.0), (15.9, 29.4, -1.0), (22.5, 6.3, -0.8), (27.1, -5.4, -0.8), (30.8, -2.2, -0.9),
        (31.5, -32.3, -1.2), (34.8, -45.7, -1.7), (39.8, -48.7, -2.0), (35.4, -79.0, -3.0), (43.8, -76.5, -3.2), (56.8, -100.3, -4.3),
        (60.2, -111.7, -4.8), (55.3, -153.1, -6.4), (60.3, -162.9, -6.4), (20.7, -99.0, -2.4), (31.3, -135.8, -4.2), (8.7, 89.4, -5.7),
        (-14.6, 133.2, -3.7), (27.1, 52.6, -6.6)])
S('ins', 'Ins', (7.10008, 46.99966), (46.9942, 7.0921, 47.0052, 7.1081), (-164, -56, 114, 76),
    ['8504483', '8571521'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platforms, Forecourt & Bus')},
    [('Bahnhofgebäude / Forecourt (main entrance)', -20.2, 27.1), ('Lagerhausstrasse (ASm Platform 11 & East Bus)', 24.3, 15.6),
     ('Bahnhofstrasse (NW Bus stop)', -32.0, 63.1), ('West station forecourt', -50.9, 36.2)],
    nds(('p23-w', -41.5, 4.9), ('p23-mid', -28.0, 1.0), ('p23-e', 6.5, -9.2), ('p4-w', -45.5, -8.4), ('p4-mid', -32.2, -12.3),
        ('p4-e', 2.5, -22.5), ('bus-nw-sw', -32.0, 63.1), ('bus-e-at', 28.1, 9.7)),
    rt(13443577, 13443576, 17457378, level=0, uic='8504483', wheelchair='yes'), nt(6469561376, uic='8504483'),
    nt(6469561386, local_ref=None, pt=None, railway=None, uic=None), wlw(0, 282851293, area='yes', highway='pedestrian', local_ref=None,
        name='Station promenade', pt=None, railway=None, ref=None, train=None), wlw(-1, 282850254, 1002777627, indoor='yes', tunnel='yes'),
    wlw(-1, 1002777629, incline=None, indoor='yes', tunnel='yes'), nt(12157691803, layer=None, level='-1;0', wheelchair='yes'),
    wlw(0, 1365306019, covered='yes'), wu('-1;0', 37884135, step_count='24'), wu('-1;0', 1002777626, 282850255),
    wuw('-1;-0.9', 1002777625, 1002777628, indoor='yes', layer=-1, tunnel='yes'), wuw('-0.9;0', 1002777624, 37884136),
    nt(983858828, bus=None, pt=None, uic=None), nt(13988504054, level=0, wheelchair='yes'),
    nt(14232671993, level=0, name='Ins, Bahnhof', uic='8571521', wheelchair='yes'),
    w0(282851653, 1473814942, 1473944478, 1074008834, 1074008835, 1074008836), dr(1365306018, 1473944473, 282851262, 282851263, 282851265,
        282851267, 282851269, 282851275, 34728885, 34728886, 34729164, 34729165, 37884134, 1296326514, 1362645515, 1362645516, 1362645517,
        1473814941, 1473944474, 1473944475, 186670837, 186670839, 27049736, 916920502, 689627380, 916920503, 361190313, 361190315,
        361190317, 362117534), tn(-1, [12643326662, [-20.8, 13.0], 12157691803], indoor='yes', layer=-1),
    fw(['p23-w', 9254435816, [-38.4, 6.2], [-30.6, 4.0], 'p23-mid', [-24.1, 2.0], [5.1, -6.5], 'p23-e', 9254435814],
        ['p23-w', [-40.3, 2.0], [-32.5, -0.3], 'p23-mid', [-26.2, -2.3], [3.4, -10.8], 'p23-e'],
        ['p4-w', 2867980994, [-42.3, -7.1], [-34.5, -9.4], 'p4-mid', [-28.1, -11.3], [1.3, -19.8], 'p4-e', 2867980991],
        ['p4-w', [-44.2, -11.2], [-36.6, -13.5], 'p4-mid', [-30.2, -15.4], [-0.4, -24.0], 'p4-e'], [13988504054, 'bus-nw-sw'],
        [2867224127, [19.14, 20.45]]),
    ft(0, [12616219991, 'bus-nw-sw', 12616219992, 12616219993, 12012136674, 13521282209, 2867997689], name='Bahnhofstrasse'),
    wy(['bus-e-at', 14232671993], bus='yes', highway='platform', level=0, name='Ins, Bahnhof', pt='platform', uic='8571521'),
    ft(0, [2867224127, 'bus-e-at'], [365708534, 9851560350, 2867224127], name='Lagerhausstrasse'),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Bern'],
    extent_cut=[[-164, -56, -55, -8], [-55, -56, -15, -24], [52, 18, 114, 76], [-10, 44, 52, 76], [-164, 48, -56, 76]],
    area_names=[(-28.0, 0.0, -1, 'Underpass'), (-20.0, 25.0, 0, 'Bahnhofplatz')])
S('interlaken-ost', 'Interlaken Ost', (7.86986, 46.69084), (46.6855, 7.862, 46.696, 7.878), (-136, -108, 402, 118),
    ['8507492', '8576376', '8508370'],
    {-2: (-4.6, 'East underpass'), -1: (-3.5, 'West underpass'), 0: (0.0, 'Platforms, Bus & Ferry pier')},
    [('Bahnhofplatz (station building)', -34, -42), ('Bus terminal (Bays A–B)', -55, -54), ('Untere Bönigstrasse (Bus C)', -50, -91),
     ('Interlaken Ost (See) (ferry pier)', -49, 96), ('Kammistrasse (west underpass north)', -40, 41, -0.34),
     ('Kammistrasse (east underpass north)', 79, 59, -0.43)],
    nds(('bus-b', -54.5, -66.2), ('bus-c', -49.9, -90.5)), wlw(0, 230306425, uic='8507492'),
    rt(7685047, 7685067, 7685085, 10038297, level=0, uic='8507492', wheelchair='yes'),
    wlw(0, 81817403, boat='yes', name='Interlaken Ost (See)', uic='8508370'),
    wlw(-2, 214275996, 724539683, 724539684, 724539685, 724539686), wu('-2;0', 306540022, 306540026, 306540027, 306540028, 306540029),
    wd('-0.31;-2', 535971658), wu('-2;-0.43', 214275995), wlw(-1, 168798173, 168798162, 724539681, 724539689, 724539690, 724539691),
    wu('-1;0', 168801494, 306540023, 306540030, 307146696), wdw('0;-1', 306540021, 306540024, 306540025), wuw('-1;-0.31', 490090404),
    wu('-1;-0.34', 168801496), wdw('-0.34;-1', 168798184), wlw('-0.34', 724539688, 1272547462), wdw('0;-0.34', 724589973),
    wuw('-0.43;0', 214275993), w0(168786330, 187844347, 911593452), wlw(0, 171385885, local_ref='A', uic='8576376'), wl(0, 168798186,
        535984989, 315776255, 1086429446, 968537481, 968537482, 968537483, 968537484, 968537485, 1272547463, 1272547464, 1272547466,
        1272547468, 185858846, 185858848, 185859472, 185859476, 168574609, 171658073, 171658074, 1086603232, 1086442974), dr(306540039,
        724683139, 724683141, 724539682, 174974056, 174974061, 168786329, 306540932, 19785243, 720918683, 26172051, 236781244, 236781245,
        214275997, 168576530, 833565052, 8066105, 168783738, 214173909, 1272547467), ft('-0.31', [5193251216, 1800020711], covered='yes'),
    fu('-0.31;0', [1800020711, 6795000577, 7629572934, 1800020726], [1800020711, 6635041291], covered='yes'),
    ft(0, [1800024056, 4822758712], covered='yes'), fw([6635041291, [22.1, -20.7], 2249289787], [2388274189, 'bus-b', 9954817758],
        ['bus-c', [-50.5, -95.3], 8960553113], [9954771539, [44.7, -26.5], [73.0, -22.0]]), wy([[-62.0, -67.5], 'bus-b', [-44.0, -64.5]],
        bus='yes', highway='platform', level=0, local_ref='B', name='Interlaken Ost, Bahnhof', pt='platform', uic='8576376'),
    wy([[-60.0, -92.1], 'bus-c', [-40.0, -88.9]], bus='yes', highway='platform', level=0, local_ref='C', name='Interlaken Ost, Bahnhof',
        pt='platform', uic='8576376'),
    modes_from_osm=True,
    extent_cut=[[110, 62, 402, 118], [130, -108, 402, -32], [40, -108, 130, -68], [-136, 42, -92, 118], [-136, 10, -88, 42]],
    area_names=[(-30, 0, -1, 'West underpass'), (50, 10, -2, 'East underpass')])
S('interlaken-west', 'Interlaken West', (7.85136, 46.68263), (46.678, 7.8445, 46.6875, 7.8585), (-72, -322, 66, 152),
    ['8507493', '8571310', '8579332', '8507169'],
    {-2: (-4.5, 'West underpass & Ferry pier'), -1: (-2.9, 'East underpass'), 0: (0.0, 'Platforms & Bus')},
    [('Bahnhofstrasse (main hall)', 20, 36), ('Interlaken West, Bahnhof (Bus A–G)', 32, 76),
     ('Interlaken West (See) (ferry pier)', -40, 22, -2), ('Fabrikstrasse (west side)', -15, 33), ('Rugenparkstrasse (Bus K–M)', 30, -68)],
    nds(('see-quay', -41.5, -53.5)), wlw(0, 186016593, uic='8507493'), wlw(0, 150644757, layer=None), wlw(-1, 718094036),
    wlw(-2, 718094037, 1097554052, 1097554053, 1097554054, 83921539, 718094033), wu('-1;0', 77103908, 651114119),
    wu('-2;0', 651114120, 718094035, 77103923, 83921535), nt(12157691814, highway='elevator', level='-1;0', wheelchair='yes'),
    nt(12157691808, highway='elevator', level='-2;0', wheelchair='yes'),
    rt(9964545, level=-2, name='Schiffskanal promenade', wheelchair='yes'),
    wlw(-2, 81817402, boat='yes', name='Interlaken West (See)', uic='8507169'), wuw('-2;0', 75126609, highway='footway'),
    wlw(0, 457977170, 457977172, 457426727, 457977171, 457977169, 457977173, 457977168, 230196918, uic='8571310'),
    wlw(0, 151877941, local_ref='K', ref='K', uic='8579332'), wlw(0, 151877942, local_ref='L', ref='L', uic='8579332'),
    wlw(-2, 943956212, incline=None), w0(718094032, 164919954, 490090395, 967883455, 1170525280, 718094034, 718094028, 171952836, 117871881,
        1571011615, 226403870, 75126597, 247607173, 675544092, 457977164, 967910082, 967883451, 967918980, 967918981, 967918982, 208944868,
        208942851, 208942850, 968473228, 968473229, 967918977, 967918978, 176440048), wdw('0;-2', 490090398), dr(75126599, 490090396),
    wy([6109389667, 3079821995, 2352375061, 2352375062, 2352375064, 6744005474, 6744005475, 6744005413, 1765146429, [13.21, 37.57],
         [13.17, 37.23], 6717778823, 6717778791, 6717778822, 6717778807, 1635420923, 1581030848, 1814971457, 6744005470, 3079821994,
         2321984105, 6744031132, 2321984104, 6744005471, 2191380403, [-30.56, -258.1], 6744005472, 6744005473, 6109389667],
        area='yes', level=0, pt='platform', railway='platform', ref='1', shelter='yes', train='yes', uic='8507493'),
    fw([907919223, [15.5, 42.5], 12157691814], [6717778790, 6717778791], [12157691808, 6106406102],
        [4540335738, 4540335734, 4540335733, 4540335735, 4540335732, 4540335736, 4540335737], [4540335737, 8954687062],
        [2387268338, 6761286407], [1647181561, 6761109099], [1647181564, 1648736517]),
    tn(-2, [6743775397, 10049647193, 6106406096], layer=-1), tn('-2;-1', [6106406096, 2043513231], incline='up', layer=-1),
    tn(-1, [2043513231, 6743775430], layer=-1), tn(-1, [2043513231, 12157691814]), tn(-2, [6106406096, 12157691808]),
    wy([[-42.2, -57.0], 'see-quay', [-40.6, -49.0]], boat='yes', level=-2, name='Interlaken West (See)', pt='platform', uic='8507169'),
    ft(-2, [10049664279, 'see-quay', 10049664280]),
    modes_from_osm=True, extent_cut=[[46, -322, 66, -108], [-72, -322, -58, -116], [-72, 82, -26, 152], [54, 138, 66, 152]],
    area_names=[(-12, 41, -2, 'West underpass'), (13, 37, -1, 'East underpass'), (-38, -258, -2, 'Straubhaarunterführung')],
    stop_areas=[['8507169', 'Interlaken West (See)', -40.0, 20.0, 'OSM covered ferry pier W81817402 & ferry_terminal N548615996 (uic_ref=8507169) at north end of Schiffskanal quay']])
S('kemptthal', 'Kemptthal', (8.70577, 47.45275), (47.4483, 8.6993, 47.4573, 8.7123), (-60, -165, 42, 165),
    ['8503304', '8575944'], {-1: (-4.7, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus station (Kemptthal, Bahnhof)', -29.2, 28.6), ('Chämtweg (east)', 30.2, 38.7, -0.55),
     ('Winterthurerstrasse (west)', -42.1, 53.8, 0.09), ('Winterthurerstrasse (south)', -54.7, 15.5, 0.34)],
    rt(9082750, wheelchair=None), wl(-1, 172560910), wl(-1, 1477866001, tunnel='yes'), wu('-0.59;0', 1366696489), wd('-1;0', 75919622),
    wu('-1;0', 1366696485, 1366696486), wd('-1;-0.55', 746716675),
    wl(0, 212684537, 1473001855, 1366696491, 1366696490, 213137775, 910348092), wd('-0.36;0', 910348091),
    wl('-0.36', 212684533, 878117143, 878117157), wu('-0.36;0.15', 212684540), wd('0.09;0.15', 746716676), wu('0;0.26', 910348093),
    dr(1366696488, 821524427, 1477866002, 119160511, 152132872, 10975072, 108132412, 10974062, 1131599894, 801375663, 119160512, 1200999017,
        746716673, 1131558866, 1131558860, 1131558859, 1443018102, 1443018103, 1443018104, 1443028880, 1443028881, 1443028882, 1443028883,
        1443028884, 1443028885, 1443028886, 1443028887, 1443028888, 1443028889, 1443028890, 1443028891, 1278938887),
    tn(-1, [896349699, 12657452257]), tn('-1;-0.59', [12657452257, 12657452248], incline='up'), fd('0.26;0.34', [7671078515, 8452071023]),
    extent_cut=[[-60, -165, -42, 10], [-60, 62, -18, 165]], spots=[], ground=[[-25.0, 28.5, 0], [30.2, 38.7, -0.55], [-47.4, 48.2, 0.15]],
    stop_names=[[-15.0, 28.7, 'Kemptthal, Bahnhof (east bay)', 'bus'], [-35.0, 28.7, 'Kemptthal, Bahnhof (west bay)', 'bus']])
S('kerzers', 'Kerzers', (7.1921, 46.97612), (46.9706, 7.1841, 46.9816, 7.2001), (-190, -176, 116, 130),
    ['8504400', '8504782'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz'), 1: (8.3, 'South footbridge')},
    [('Bahnhofgebäude / Bahnhofplatz (main entrance)', 58.0, -114.0), ('Bahnhofplatz (east crossing)', 87.2, -93.2),
     ('Bahnhofplatz Süd (Bus South)', 55.2, -162.5), ('Unterwerk (west Platform 6 ramp)', -26.6, -82.6, -0.39),
     ('Stellwerk (south underpass stairs)', 28.7, -106.3)],
    nds(('p3-stair-foot', 40.3, -87.8), ('stellwerk-foot', 31.9, -98.4), ('bus-s-n', 55.2, -162.5), ('bus-s-at', 53.7, -168.0),
        ('bus-s-s', 52.4, -172.5)), wlw(0, 146406273, 32731818, 73908865, 73908867, train='yes', uic='8504400'),
    nt(1244208572, 29383768, uic='8504400'), wlw(-1, 33239197, indoor='yes', tunnel='yes'), wu('-1;0', 146406253, step_count='24'),
    wuw('-1;0', 33239198, 73912059), wuw('-1;-0.39', 73908863), wuw('-0.39;0', 1539183986), wlw('-0.39', 33239202),
    w0(73908864, 146406258, 1260491317, 1260491318, 1260491319, 1260491320), wl(1, 146406259), wd('1;0', 146406254, step_count='48'),
    wu('0;1', 146406255, step_count='51'), nt(250750513, bus=None, highway=None, pt=None, uic=None), wlw(0, 1544614255, uic='8504782'),
    dr(73908866, 146406257, 361296904, 173250003, 173250005, 15027392, 27956664, 33239249, 33239259, 34851020, 146406256, 153254620,
        173255716, 361296893, 363213399, 363213400, 363213401, 964036926, 964036927, 1471605917, 1482776663, 1489064908, 1489064912,
        1489064913, 1489064916, 1489369698, 1489369699, 1489369700, 1489369701, 1489369702, 1489369703, 1489369704, 1489369705, 1489369706,
        1489369721, 1498969841, 1498969842, 1539183985),
    tn(-1, [377105002, 'p3-stair-foot'], [1596790877, 'stellwerk-foot'], indoor='yes', layer=-1),
    stp('-1;0', ['p3-stair-foot', 1596790994], step_count='26'), stp('-1;0', ['stellwerk-foot', 1596790806], step_count='23'),
    fu('-0.39;0', [377104954, [-22.0, -115.0], 12849820590, 1596790662], name='Unterwerk'),
    ft(0, [14049536292, 1596790789, [58.0, -114.0], 1596790799], [14049536291, 1840960581], covered='yes', name='Bahnhofplatz'), ft(0,
        [14049536291, 250750513], [14049536291, [54.0, -148.0], 'bus-s-n'], [[54.0, -148.0], 1596790658],
        [11715964370, 11715940165, 11715964369, 250750513, 8516054324, 'bus-s-n'], name='Bahnhofplatz'),
    wy(['bus-s-n', 'bus-s-at', 'bus-s-s'], bus='yes', highway='platform', level=0, name='Kerzers, Bahnhof', pt='platform', uic='8504782'),
    credits=['© swisstopo', 'Mensuration officielle Canton de Fribourg'],
    extent_cut=[[-190, -176, -45, -75], [-190, -75, -90, 10], [-10, 45, 50, 130], [-50, 85, -10, 130], [18, 70, 116, 130],
        [85, -176, 116, -110]],
    area_names=[(30.0, -95.0, -1, 'Underpass'), (72.0, -98.0, 0, 'Bahnhofplatz')])
S('kilchberg', 'Kilchberg ZH', (8.547945, 47.324215), (47.3211, 8.5431, 47.3273, 8.5521), (-60, -175, 50, 170),
    ['8503200', '8590673'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Street level'), 1: (8.0, 'Footbridge')},
    [('Bus stop (Bahnhof)', 17, 38), ('Weinbergstrasse (footbridge)', -31.3, -16.7, 1),
     ('Weinbergstrasse (stairs, north-west)', -36, 63.3, 0.73), ('South underpass (east mouth)', 39.3, -139.4, -0.85),
     ('Weinbergstrasse (south)', 23.9, -170.6)],
    nds(('liftW', -5.9, -10.8)), nt(12157691829, 12157691830, level='0;1'), wl(1, 16504019), wl('0;1', 111640650, 33051102),
    wl(-1, 639113551), wl('-1;0', 639113548, 639113549, 639113550, 639113547), wl('0;0.73', 111640639), wd('-0.85;-0.74', 111640624),
    wl('-0.74;0', 111640651), wl('-0.85;-0.23', 111640626), wl('-0.23;0', 111642619), wl('-0.23', 904194125, 904194124),
    dr(111640637, 111640622),
    ft(1, [1271393412, 1271393444, 'liftW', 170405935], [12157691829, 'liftW'], [12157691830, 170405935], bridge='yes', layer=1),
    fw([1271393463, 13168232582, 1271393438]), fd('-0.74;0', [1271393438, 1271393476]),
    level_height=4.0,
    extent_cut=[[-60, -175, 18, -110], [-60, -110, -2, -60], [-60, -60, -12, -22], [-60, -22, -40, -8], [-60, -8, -26, 55],
        [-60, 55, -40, 72], [-60, 72, -34, 110], [-60, 110, -46, 170], [30, -120, 50, 170], [45, -175, 50, -139]],
    spots=[(42.0, -151.0, -0.7)])
S('kloten', 'Kloten', (8.58255, 47.44781), (47.4446, 8.5778, 47.451, 8.5874), (-150, -105, 175, 125),
    ['8503308', '8587420', '8590693'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Forecourt (station building)', 88, 92), ('South-east side (east underpass)', 100.9, 37.0),
     ('Breitistrasse (east underpass)', 136.7, 10.8, -0.24), ('North-west side (west underpass)', -95.4, 1.7),
     ('South side (west underpass)', -83.5, -92.6)],
    wu('-1;0', 104482680), wl('0;-1', 633731423), wt(633731424, level=None), wl(-1, 104482686, 633731420), wl('-1;-0.48', 104482690),
    wl('-0.48;0', 104482671), wt(1237480634, 1237480633, highway='steps'), dr(43067402, 639113562, 1384364348),
    tn(-1, [539515656, 1205536563], layer=-1), tn('-1;-0.72', [1205536563, 1205536536, 1998528165, 539515651], incline='up', layer=-1),
    fw([5981940724, 5981940725]), fd('0;-1', [5981940725, 5981940726, 539515656]),
    level_height=4.0, area_names=[(100, 55, -1, 'East underpass'), (-97, -40, -1, 'West underpass')], ground=[[92, 100, 0], [115, 15, 0]])
S('knonau', 'Knonau', (8.4667, 47.22062), (47.217, 8.461, 47.2245, 8.4725), (-90, -166, 95, 166),
    ['8502226', '8583364'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus stop (Chamstrasse, north-bound)', -49.0, -43.4, -0.17), ('Bus stop (Chamstrasse, south-bound)', -56.5, -47.9, -0.17),
     ('Chamstrasse (west ramp)', -55.7, -26.6, -0.24), ('Zürichstrasse (east underpass)', 71.4, -12.3)],
    wl(-1, 25118287, 881254197, 881254198, 881254199), wd('-1;0', 132039562, 132039563, 414784000, 414784001), wu('-0.55;0', 513237638),
    wl(0, 1149008039, 582690167, 513237636, 513237637, 181044221, 642593083, 1208767499), wl(0, 582690168, highway='footway'), dr(25118286,
        25118285, 25118288, 175833172, 760886168, 1125260693, 183056068, 547961112, 760886166, 1208767486, 229648567, 513237635, 25118291,
        38731446, 209190571, 229690122, 406997850, 406997851, 1424660522, 1424660523, 1424656832, 1424656834, 1424659283),
    fu('-1;-0.55', [273482692, 8196276157, 5017539593]), fu('-0.55;-0.24', [5017539593, 13094975934]), ft(-1, [273482691, 8196276147]),
    fu('-1;0', [8196276147, 10689614411]), ft(None, [13094977582, 5294105019, 10290119849, 7108553646, 14403367505, 2382162495]),
    extent_cut=[[-90, -166, -42, -85], [-90, 45, -48, 166]],
    spots=[(-55.7, -26.6, -1.4), (-63.8, -30.5, -1.4), (-43.4, -56.7, -0.8), (36.8, 60.5, -1.4), (9.3, 128.9, -2.2)],
    ground=[[-40.4, -63.3, 0], [-51.6, -59.6, 0], [71.4, -12.3, 0]],
    stop_names=[[-61.0, -47.0, 'Knonau, Bahnhof (towards south)', 'bus'], [-48.0, -36.0, 'Knonau, Bahnhof (towards north)', 'bus']])
S('konolfingen', 'Konolfingen', (7.62124, 46.88042), (46.8749, 7.6132, 46.8859, 7.6292), (-145, -80, 115, 82),
    ['8508202', '8588253'], {-1: (-4.5, 'Underpass & South Exit'), 0: (0.0, 'Platforms & Bus')},
    [('Bahnhofgebäude (main entrance)', -6.4, 32.3), ('Burgdorfstrasse 6a (Platform 2 / WC)', -15.3, 18.6),
     ('Bahnhofplatz (Bus Konolfingen, Bahnhof)', 6.6, 46.5), ('Emmentalstrasse (south underpass)', 19.1, -13.4, -1),
     ('Kreuzplatz / Burgdorfstrasse Süd (south path)', -24.2, -42.0, -1)],
    mvs((1866974763, 79.1, 67.4), (1866974759, 78.0, 69.2), (5751841329, 38.54, 28.73), (6924906878, 37.68, 30.05),
        (6924906875, 39.4, 27.41), (6924906877, 15.42, 15.96), (6924906876, 16.95, 13.55)), nds(('p34-portal', 16.25, 14.66),
        ('p56-portal', 24.0, 2.55), ('p34-sw', -8.5, 1.6), ('p34-mid', 9.5, 10.5), ('p34-ne', 40.5, 30.2), ('p56-sw', 20.5, 0.3),
        ('p56-ne', 48.5, 17.8), ('up-lift-jct', -3.5, 20.3)), wlw(0, 176136314, ref='2', uic='8508202'),
    rt(10225617, level=0, ref='3;4', uic='8508202', wheelchair='yes'), rt(10225618, level=0, ref='5;6', uic='8508202', wheelchair='yes'),
    wlw(-1, 489126609), nt(12157691828, highway='elevator', level='-1;0', wheelchair='yes'), wu('-1;0', 606745348, 1273868445, layer=None),
    wlw(0, 1481245614, uic='8588253'), w0(739603050, 1273868443, 1492610323, 1467721616, 1093523659, 1467728471, 1273868444), dr(606745358,
        606745356, 739586125, 637077393, 637077394, 233341480, 739603051, 739603840, 606745350, 606745352, 606745354, 1087060603,
        1087060612, 1467721615), tn('-1;-0.66', [5751841330, 'p34-portal'], incline='up', layer=-1),
    fu('-0.66;0', ['p34-portal', 5751841329]), tn('-1;-0.67', [5751841324, 'p56-portal'], incline='up', layer=-1),
    fu('-0.67;0', ['p56-portal', 5751841323]),
    fw([11828777113, 'p34-sw', [-6.8, 2.8], [3.2, 9.7], 'p34-mid', [14.5, 16.9], [36.9, 31.2], 'p34-ne', 5751841329],
        ['p34-sw', [-5.3, -1.2], [6.2, 5.2], 'p34-mid', [17.7, 12.6], [39.9, 26.7], 'p34-ne'],
        ['p56-sw', [22.4, 4.9], [45.0, 19.0], 'p56-ne', 5751841323], ['p56-sw', [25.6, 0.2], [47.8, 14.0], 'p56-ne'],
        [11828777100, 13518769152]), tn(-1, [4814025446, 5751841324, 5751841330, 'up-lift-jct', 4814025445], layer=-1, width='5'),
    tn(-1, ['up-lift-jct', 12157691828], layer=-1),
    ft(0, [12157691828, 11828777098], [12157691828, 5751840720], [11828777098, 13518769150, 11828777099], covered='yes'),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Bern'], extend_platforms=['2'], area_names=[(7, 4, -1, 'Underpass')])
S('kreuzlingen', 'Kreuzlingen', (9.16853, 47.65284), (47.648, 9.16, 47.6575, 9.177), (-136, -104, 166, 94),
    ['8506131', '8573376'], {-1: (-4.3, 'Underpasses'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building)', 55, -49), ('Bus terminal (Bays A–D)', 112, -49),
     ('Bahnhofstrasse South (East underpass)', 68, -69), ('Schoderbach / North (East underpass)', 52, 49),
     ('Bahnhofstrasse West (West underpass)', -99, 2), ('Döbeliweg North (West underpass)', -68, 87)],
    nds(('bus-a', 95.4, -44.6), ('bus-b', 111.7, -49.3), ('bus-c', 127.2, -54.3), ('bus-d', 140.4, -58.9), ('bus-u', 91.5, -63.0),
        ('p23-eramp-bot', 60.5, -14.8)), wlw(0, 66531128, uic='8506131'), rt(10304059, level=0, uic='8506131', wheelchair='yes'),
    wlw(0, 799600527, layer=None), wlw(-1, 301713347, 301713348, 301713354, tunnel='yes'), wdw('0;-1', 581547402, 66619999),
    wd('0;-1', 581547393, 581547398, 581547405), wu('-1;0', 301713346), wuw('-1;0', 911518715), wd('0;-0.4', 966417790),
    wdw('0;-0.33', 912457017), wlw(-1, 912457018, incline=None, tunnel='yes'), wdw('0;-0.49', 747500153, 995999329),
    wdw('-0.49;-1', 960092810), wlw('-0.49', 136213748), wl(0, 747500152, 747681492, 747681493, 960092811, 891767914, 904695867, 904695869,
        712009618, 1307897350, 99801226, 712009619, 983675782, 911299135, 966417789),
    dr(106939507, 301713349, 581547404, 909416931, 639307489, 1123453918, 1123453919, 26577990, 385768627, 1091886567, 1427081944),
    fw([6995383107, 8288376453, 'bus-a', 'bus-b', 'bus-c', 'bus-d', 10274332516, 1391744173], [6994416214, 'bus-u', 8401832410]),
    wy([[90.5, -43.1], 'bus-a', [100.3, -46.1]], bus='yes', highway='platform', level=0, local_ref='A', name='Kreuzlingen, Bahnhof',
        pt='platform', ref='A', uic='8573376'), wy([[106.8, -47.8], 'bus-b', [116.6, -50.8]], bus='yes', highway='platform', level=0,
        local_ref='B', name='Kreuzlingen, Bahnhof', pt='platform', ref='B', uic='8573376'), wy([[122.3, -52.7], 'bus-c', [132.1, -55.9]],
        bus='yes', highway='platform', level=0, local_ref='C', name='Kreuzlingen, Bahnhof', pt='platform', ref='C', uic='8573376'),
    wy([[135.6, -57.3], 'bus-d', [145.2, -60.5]], bus='yes', highway='platform', level=0, local_ref='D', name='Kreuzlingen, Bahnhof',
        pt='platform', ref='D', uic='8573376'), fd('0;-1', [3058055488, 'p23-eramp-bot']),
    tn(-1, ['p23-eramp-bot', 3058055492], [8476402529, 8476402530, 8476402531, 8476402532], layer=-1), fd('0;-0.4',
        [8460273467, 14010898694, 14010898695, 8467285188, 14010898696, 8467285190, 14010898697, 14010898698, 8467285191, 14010898699,
         8941048661]), fd('-0.4;-1', [8941048661, 14010898700, 8467285189, 3058055481]), ft(-1, [3058055481, 3058055495]),
    tn('-1;-0.33', [8476402532, 8476402525], incline='up', layer=-1),
    modes_from_osm=True,
    extent_cut=[[-136, -104, 30, -48], [-45, 52, 42, 94], [85, 58, 166, 94], [-136, 70, -102, 94], [132, -104, 166, -86]],
    area_names=[(73, -38, -1, 'East underpass'), (-96, 35, -1, 'West underpass')])
S('kuesnacht-goldbach', 'Küsnacht Goldbach', (8.57621, 47.326445), (47.3228, 8.571, 47.33, 8.5814), (-130, -178, 120, 178),
    ['8503141'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Zürichstrasse (platform 1)', -15.7, 34.0), ('Kusenstrasse (middle underpass)', -34.1, -31.2, -1.2),
     ('Goldbacherstrasse (north)', -118.9, 153.2, -1), ('Boglerenstrasse (south)', 100.9, -159.5, -1.2),
     ('Schiffliweg (east)', 58.7, -62.0)],
    wl(-1, 55489916, 52880241, 54375592, 8423485, 54375372), wd('-1;0', 639307502, 639307504, 108005069), wd('-1.20;-1', 108005067),
    wu('-1;0', 114223358, 639307497), wl('-1.20', 15242513, 217651896, 1430792758), wu('-1.20;0', 50656244, 50656237, 537507741),
    wt(50655990, highway='footway'), dr(639307499, 1327215785, 639307500, 55423627, 708451389, 54375423, 39215598, 140644517, 144489208,
        39215550, 55423374, 39215520, 1350010626, 217651897),
    extent_cut=[[18, 55, 120, 178], [78, -50, 120, 55], [-130, -178, -42, 30]],
    spots=[(-15.7, 34.0, 0.2), (24.0, 58.0, 2.1), (58.7, -62.0, -0.6), (76.5, -54.8, 1.0)])
S('la-chaux-de-fonds', 'La Chaux-de-Fonds', (6.82599, 47.09863), (47.094, 6.819, 47.103, 6.833), (-195, -120, 120, 95),
    ['8504314', '8504764', '8510897'],
    {0: (0.0, 'Place de la Gare, Hall, Bus & Underpass'), 1: (3.5, 'Platforms'), 2: (16.6, 'Rue du Commerce')},
    [('Place de la Gare (main hall)', -77.4, 7.6), ('Bus terminal (Bays A–E)', -108.0, 15.0),
     ('Avenue Léopold-Robert (Bays J & K)', -149.0, 52.3), ('Rue du Commerce (south lift)', -9.1, -78.9, 2)],
    rt(9379555, 9379557, 9379556, level=1, train='yes', uic='8504314', wheelchair='yes'), wl(1, 155125203, layer=None), w0(138417094,
        1118666122, 1121092824, 1121092823, 1375084842, 1118666123, 1118666124, 1118666125, 741313368, 1121092831, 1121092832, 1121092833,
        1121092834, 1121092835, 1121092836, 1121092837, 1121092838, 1121092839, 1121092840, 1121092841, 588856670, 588856671, 588856672,
        781129568, 874415295, 875858190, 1121092825, 1121092826, 1121092827, 1121092828, 1121092829, 1121092830, 1125221457, 948847695,
        991701547, 991701550, 1000589779), wdw('1;0', 1228698951, 1203966907, 1203966906), wu('0;1', 675252250, 675252247),
    wlw(0, 875858185, 875858186, 875858187, 875858188, 875858189, bus='yes', uic='8504764'), nt(2122534520, level='0;2', wheelchair='yes'),
    wlw(2, 202280545, 1424924308), dr(1199248850, 556506853, 1131114948, 1173273585, 1379872206, 1050734205, 1131114974, 24521014,
        1219241794, 29144110, 1375084851, 1424924309, 1501287253, 1000589780, 1000589783, 991701548, 991701549, 36274987, 1154975182,
        1375084841), fw([9236007926, [-176.3, 52.3]], [8783765042, [-149.0, 52.3]]),
    level_height=3.5, modes_from_osm=True,
    extent_cut=[[-195, 76, 30, 95], [-195, -120, -145, 36], [-145, -120, -118, -25], [-65, -120, 120, -84], [0, -84, 120, -35],
        [45, -35, 120, 15], [85, 15, 120, 35]],
    area_names=[(-40, -40, 0, 'Main underpass'), (-69, -2, 0, 'Station hall'), (-170, 50, 0, 'Avenue Léopold-Robert')])
S('lachen-sz', 'Lachen SZ', (8.85266, 47.18987), (47.1888, 8.849, 47.1912, 8.8562), (-212, -74, 162, 66),
    ['8503220', '8574478'], {-1: (-3.8, 'Underpasses'), 0: (0.0, 'Platform 2/3, Bahnhofplatz & Bus')},
    [('Bahnhofplatz / Bus A & B (north)', 15.5, 40.9), ('Bahnhofplatz East (NE ramp)', 40.3, 51.7),
     ('Bahnweg (south underpass)', 33.2, -5.6), ('Auhofstrasse North (west underpass)', -191.1, -20.5),
     ('Auhofstrasse North portal (west underpass)', -205.2, -17.4, -1), ('Auhofstrasse South (west underpass)', -178.7, -53.6)],
    wlw(0, 122713193, train='yes', uic='8503220'),
    wlw(-1, 42771376, 1544036268, 430075113, 430075105, 430075110, 122713203, 86636460, 1544043105, 1544046081), wd('0;-1', 639316928),
    wdw('0;-1', 639316929), wu('-1;0', 89740188, 122713200, 430075104), wdw('0;-1', 85524284, layer=None), wd('0;-0.53', 639316931),
    wlw(0, 150496950, bus='yes', local_ref='A', ref='A', uic='8574478'),
    wlw(0, 150320792, bus='yes', local_ref='B', ref='B', uic='8574478'), wlw(0, 39521236, 42771397, 122713196, highway='footway'),
    w0(42771377, 1244191912, 1544043104, 1544046082, 1548819697, 642592293, 642592294, 45542745, 45542748, 34956909, 694455449, 1126170481,
        1126170482, 122713201, 42771398), dr(45542746, 1518293343, 45542747, 1518293344, 639316930, 1244177620, 122713198, 430075112,
        53748117, 430075102, 430075108, 122713202, 122713204, 736953842, 1518293352, 1518293351, 1518293353, 1518265254, 757512965,
        757512966, 757512968), tn('0;-1', [580663943, 13857507370, 534815776], incline='down', layer=-1),
    stp('-1;0', [534815776, 13857507371, 580663947], layer=-1, tunnel='yes'),
    fd('0;-1', [6024366517, 6024366518, 6024366519, 14045858687], covered='yes'),
    ft(0, [1634069854, 6024366517], [1634069854, 534815775], covered='yes'),
    fw([1634069851, 14087428805], [1634069851, 1632463231], [1632463231, 11746611306]),
    stp('-1;0', [1370474833, 4293380314, 1370474835], layer=-1),
    modes_from_osm=True, extent_cut=[[-212, 10, -52, 66], [-135, -74, 162, -22], [66, -22, 162, 10], [72, 48, 162, 66]],
    area_names=[(23.0, 12.0, -1, 'Main underpass'), (-188.0, -45.0, -1, 'Auhofstrasse underpass')])
S('lancy-pont-rouge', 'Lancy-Pont-Rouge', (6.12489, 46.18595), (46.182, 6.118, 46.1905, 6.132), (-95, -190, 295, 295),
    ['8516155', '8589098', '8592679'], {0: (0.0, 'Esplanade, Place & Tram/Bus'), 1: (6.4, 'Platforms 1/2')},
    [('Place de Pont-Rouge (west concourse & lift)', 8.0, 106.2), ('Esplanade de Pont-Rouge (east passage)', 55.8, 86.5),
     ('Route de Chancy (north stairs & Tram 17)', 6.4, 181.8), ('Carrefour de l’Étoile (Tram 15/17 & Bus)', 219.1, 159.2)],
    rt(7822135, level=1, ref='1;2', train='yes', uic='8516155', wheelchair='yes'), wl(1, 547727815, 547727816, 75889034, 302763134,
        735388012, 735388013, 75889047, 302763133, 302941188, 75889022, 76028777, 76032304, 302018051, 302018103, 302018954, 302032741,
        302032742), nt(12157691806, level='0;1', wheelchair='yes'), wuw('0;0.2', 547727813), wuw('0.2;1', 749868595),
    wu('0;1', 547725434, 547725437), wd('1;0.4', 547725440), wd('0.4;0', 1332697957), w0(754072344, 749478954, 749868592, 679486116,
        1332697955, 1332697954, 1332697956, 1332697958, 1290051135, 1290051136, 761952265, 761952266, 764370442, 749868593, 753706654,
        915628622, 1273101425, 1487568924, 679486121, 679486120, 342120230, 1290051145),
    wlw(0, 651694973, ref='A', tram='yes', uic='8589098'), wlw(0, 651694974, local_ref='P', ref='B', tram='yes', uic='8589098'),
    wlw(0, 679486127, bus='yes', ref='D', uic='8589098'), wlw(0, 679486129, bus='yes', ref='C', uic='8589098'),
    wlw(0, 642067381, ref='F', tram='yes', uic='8592679'), wlw(0, 642067380, ref='G', tram='yes', uic='8592679'),
    wlw(0, 679486103, bus='yes', ref='H', uic='8592679'), wlw(0, 679486101, bus='yes', ref='I', uic='8592679'),
    nt(2256138198, highway=None), dr(1095471062, 1273133986, 1332651368, 1581401678),
    fw([11961111966, 12157691806, 5292140896], [6110784649, 430035979]),
    level_height=6.4, modes_from_osm=True, modes={'8592679': 'bus'}, extent_cut=[[-95, -190, -28, -5], [65, -190, 295, 70]],
    area_names=[(-20, 80, 0, 'Place de Pont-Rouge'), (140, 110, 0, 'Esplanade de Pont-Rouge'), (35, 152, 0, 'Central-north underpass'),
        (35, 194, 0, 'North underpass')])
S('landquart', 'Landquart', (9.55425, 46.96657), (46.9615, 9.5465, 46.9725, 9.5625), (-86, -226, 76, 202),
    ['8509002', '8574569', '8502470'], {-1: (-4.6, 'Underpasses & Fashion Outlet'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building)', 44, 88), ('Bahnhofstrasse (Bus A-D)', 45, 100),
     ('Fashion Outlet North (west underpass)', -60, 74, -1), ('Fashion Outlet South (Outlet Nord)', -60, -84, -1)],
    nds(('p4-n-portal', -46.17, 63.07), ('p4-s-portal', -28.59, -66.52), ('p23-n-portal', -29.85, 65.57), ('p23-s-portal', -12.1, -64.92),
        ('p56-n-portal', 15.21, 72.49), ('p56-s-portal', 33.15, -58.39)),
    rt(10488309, 10488310, 10488311, level=0, uic='8509002', wheelchair='yes'), wlw(0, 244528778, uic='8509002'),
    wlw(0, 890082924, ref='A', uic='8574569'), wlw(0, 890082923, ref='B', uic='8574569'), wlw(0, 890082925, ref='C', uic='8574569'),
    wlw(0, 890082926, ref='D', uic='8574569'), wdw('0;-1', 639316939),
    wlw(-1, 993463968, 759015994, 47245775, 639316949, 639316950, 47251034, 45741417), wd(-1, 639316948), wl(0, 244606669, 639316940,
        1497924211, 1497924214, 1497924215, 1517695848, 1146605761, 1146648245, 169639631, 835358370, 1352703350, 1352703351, 1352703352,
        1352703353, 1352703354, 1352703355, 1352703356, 1352703357, 1416886397, 1416886398, 966221739, 966221740, 966221741, 966221742,
        966221743, 966221744), dr(1181781253, 639316934, 639316943, 639316935, 639316942, 1452018373, 639316944, 993458459, 993458460,
        993458462, 993458463, 1084301409),
    fw([8880142235, 8273520232], [8273520231, 8880142240], [8880142236, 8273520230], [8273520229, 8273520232], [1808096094, 12516150306]),
    wy([[-74.45, -134.86], 602103091], bus='yes', highway='platform', level=-1, name='Landquart, Outlet Nord', pt='platform',
        uic='8502470'), fd('0;-0.73', [6024366526, 'p4-n-portal'], [6024366541, 'p56-s-portal']),
    tn('-0.73;-1', ['p4-n-portal', 13316883560], ['p56-s-portal', 13316908138], incline='down', indoor='yes'),
    fd('0;-0.72', [6024366539, 'p4-s-portal']), tn('-0.72;-1', ['p4-s-portal', 13316908145], incline='down', indoor='yes'),
    fd('0;-0.75', [6024366527, 'p23-n-portal']), tn('-0.75;-1', ['p23-n-portal', 13316883557], incline='down', indoor='yes'),
    fd('0;-0.74', [6024366537, 'p23-s-portal'], [6024366528, 'p56-n-portal']),
    tn('-0.74;-1', ['p23-s-portal', 13316908141], ['p56-n-portal', 13316883554], incline='down', indoor='yes'),
    extent_cut=[[-86, -226, -32, -145], [56, -226, 76, 20], [56, 165, 76, 202]], area_names=[(-10, 80, -1, 'Underpass')])
S('langenthal', 'Langenthal', (7.78403, 47.21703), (47.2115, 7.7755, 47.2225, 7.7925), (-170, -172, 168, 172),
    ['8508100', '8576937'],
    {-3: (-6.5, 'Aarwangenstrasse underpass'), -2: (-5.2, 'Main underpass'), -1: (-4.0, 'West underpass'),
     0: (0.0, 'Street level & Platforms')},
    [('Eisenbahnstrasse (station building)', 51, 8), ('Bus terminal (Bays A–H)', -75, -112), ('West underpass (north exit)', -98, -42),
     ('North plaza (ASm & Main underpass)', 18, 91), ('Aarwangenstrasse (east underpass)', 141, 99, -3)],
    nds(('bus-a-1', -85.0, -114.5), ('bus-a-2', -79.0, -110.0), ('bus-b-1', -66.5, -101.0), ('bus-b-2', -60.5, -96.5),
        ('bus-c-1', -71.0, -120.5), ('bus-c-2', -65.0, -116.5), ('bus-d-1', -95.0, -126.0), ('bus-d-2', -87.0, -121.0),
        ('bus-e-1', -145.0, -165.0), ('bus-e-2', -138.0, -159.0), ('bus-fgh-1', -102.0, -144.0), ('bus-fgh-2', -94.0, -137.0),
        ('south-st-foot', 38.6, 15.1)), wlw(0, 159387638, uic='8508100'),
    rt(10756258, level=0, ref='1;12;13', uic='8508100', wheelchair='yes'), wlw(0, 159387640, area='yes', uic='8508100'),
    rt(7596651, level=0, ref='2;3', uic='8508100', wheelchair='yes'), rt(7596650, level=0, ref='4;5', uic='8508100', wheelchair='yes'),
    wlw(-1, 246655077, 1316957757, tunnel='yes'), wu('-1;0', 159387628, 159387635, 1316957756), wd('0;-1', 159387630),
    wlw(0, 1337936855, highway='footway'), wl(-2, 1323145428), nt(12243896239, 12144602147, level='-2;0', wheelchair='yes'),
    wlw(-2, 1292834993, 1306394190, 1319430094, 1323145431, 1323145432, 1416094190, tunnel='yes'), w0(1323145439, 1312067578),
    wd('0;-2', 1323145427), wu('-2;0', 1292834998), wuw('-2;0', 1323145426), wlw(-3, 1136669341, tunnel='yes'),
    wlw(-3, 1136669340, 1033445724), wu('-3;0', 1033613997), wlw(0, 184568546, 20566687, layer=None), wd('0;-3', 204209574),
    dr(1319430093, 1323145429, 1235489387, 1323145438, 1339433021, 1136669339, 1136669338, 204209571, 204209573, 338685224),
    wy(['bus-a-1', 'bus-a-2'], bus='yes', highway='platform', level=0, local_ref='A', name='Langenthal Bahnhof', pt='platform', ref='A',
        uic='8576937'), wy(['bus-b-1', 'bus-b-2'], bus='yes', highway='platform', level=0, local_ref='B', name='Langenthal Bahnhof',
        pt='platform', ref='B', uic='8576937'), wy(['bus-c-1', 'bus-c-2'], bus='yes', highway='platform', level=0, local_ref='C',
        name='Langenthal Bahnhof', pt='platform', ref='C', uic='8576937'), wy(['bus-d-1', 'bus-d-2'], bus='yes', highway='platform',
        level=0, local_ref='D', name='Langenthal Bahnhof', pt='platform', ref='D', uic='8576937'), wy(['bus-e-1', 'bus-e-2'], bus='yes',
        highway='platform', level=0, local_ref='E', name='Langenthal Bahnhof', pt='platform', ref='E', uic='8576937'),
    wy(['bus-fgh-1', 'bus-fgh-2'], bus='yes', highway='platform', level=0, local_ref='F;G;H', name='Langenthal Bahnhof', pt='platform',
        ref='F;G;H', uic='8576937'), fw(['bus-b-2', 11828933413], ['bus-b-1', 'bus-a-2'], ['bus-b-1', 'bus-c-2'], ['bus-c-1', 'bus-d-2'],
        ['bus-a-1', 'bus-d-2'], ['bus-d-1', 'bus-fgh-2'], ['bus-fgh-1', 'bus-e-2'], [13104010012, [19.0, 2.5]], [12243896240, 11985345871],
        [12210503650, 12365030269, 12478264267]), fu('-2;0', [12210503649, 12210503650], [12243864499, 2047962552]),
    tn(-2, [11985304555, 'south-st-foot']), stp('-2;0', ['south-st-foot', 13013537900]),
    tn('0;-0.44', [3458082895, 2528522597], incline='down'), tn('-0.44;-0.68', [2528522597, 2528522594], incline='down'),
    tn('-0.68;-1.93', [2528522594, 2528522601], incline='down'), tn('-1.93;-3', [2528522601, 9522596053], incline='down'),
    extent_cut=[[-170, 20, -25, 172], [-170, -172, -148, -110], [35, -172, 168, -25], [-35, -172, 35, -80]],
    area_names=[(18, 45, -2, 'Main underpass'), (-72, -55, -1, 'West underpass'), (128, 115, -3, 'Aarwangenstrasse underpass')])
S('langnau-gattikon', 'Langnau-Gattikon', (8.543963, 47.28738), (47.2829, 8.5375, 47.2919, 8.5505), (-82, -92, 42, 92),
    ['8503097', '8573161'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz / Bus stop', -20.5, -15.5), ('Stationsstrasse (south-west)', -20.3, -68.1),
     ('South-east ramp (east side)', 18.3, -86.6, -0.26), ('North-east ramp (east side)', 3.6, 87.0, -0.32),
     ('Sihltalstrasse (north stairs)', -29.0, 71.3, 0.45), ('Langnau village (west stairs)', -58.1, 60.2, 0.84),
     ('Langnau village (west ramp)', -79.2, 71.3, 1.24)],
    nds(('island_ramp_top', 0.65, 39.2)),
    wl(0, 157114280, 1226577016, 157114282, 157114283, 110980718, 111425526, 688238887, 110980710, 1296395649, 1296395650),
    wl(0, 703433061, highway='footway', name='Stationsstrasse', oneway=None),
    wl(0, 688238888, 27313160, 603435043, highway='footway', name='Bahnhofplatz', oneway=None), wd('0;-1', 111425558),
    wl(-1, 111425577, 38376426, 38376427, 703921409), wu('-1;0', 111425529), wu('-1;-0.26', 1156533981, 1156533983),
    wd('-0.32;-1', 26526218), wl('-0.32', 26526217, 587372853), wu('-0.83;-0.63', 38376429), wu('-0.63;0.45', 1226607397),
    wd('-0.32;-0.58', 38376431), wu('-0.32;0.84', 26526216), wu('-0.32;1.24', 27205723), dr(217490728, 1382772078, 38376430, 110980715,
        110980716, 110980719, 38376432, 27313161, 998913180, 1000244262, 1000244264, 1156533987, 1226577011, 1226577013, 1226607400,
        1226607401, 1278328048, 1278328049, 1339397868),
    fw([1265471974, 1693490003, 11374086791, 12012651828, 1265472045], [1693489997, 1693490002, 1693490012, 1693490015, 1693490016]),
    ft('-0.26', [6609815197, 2267585067, 2267585069, 2267585072]), fd('-0.32;-1', [290739134, 290739135]), ft(-1, [290739135, 453455739]),
    tn('-1;-0.91', [453455739, 1265471966], incline='up', layer=-1), tn('-0.91;-0.83', [1265471966, 453455737], incline='up', layer=-1),
    wy([1265471994, 1265471952, 1269511724, [2.11, 52.9], [0.89, 52.81], [1.88, 39.71], [-0.61, 39.52], [-1.71, 53.93], [-2.85, 53.85],
         1269511742, 1265471994],
        area='yes', pt='platform', railway='platform', ref='2;3', shelter='yes'), fu('-0.91;0', [1265471966, 'island_ramp_top']),
    fd('-0.58;-0.63', [453455742, 290739136]), fu('-0.63;0', [290739136, 11374366504, 290739138, 12012651826]),
    layers=LAYERS_3, area_names=[(6, -65, -1, 'South underpass'), (-4, 65, -1, 'North underpass')])
S('langwiesen', 'Langwiesen', (8.6619, 47.68347), (47.68067, 8.6579, 47.68627, 8.6659), (-62, -30, 118, 66),
    ['8503426', '8510037'], {-1: (-3.7, 'Underpass'), 0: (0.0, 'Platform')},
    [('Hauptstrasse / Bus stop (west)', 67.1, 52.9, -1.13), ('Hauptstrasse / Bus stop (east)', 108.0, 45.2, -1.17),
     ('Hauptstrasse (north crossing)', 86.3, 59.8, -1.21), ('Bahnstrasse (south underpass)', 90.3, -21.0, -0.83),
     ('Bahnstrasse (west)', -19.8, -4.2)],
    nds(('up_s', 92.9, -14.5)), wt(236831893, area='yes'), wl(0, 236831891, 1454032950, 1454032951, 236831890),
    wt(79388177, 25336073, name='the footpath'), wt(1354149267, 1354149254, name='Hauptstrasse'), dr(25336898, 253257570, 79388175,
        1354149268, 1354149266, 1354149242, 27589800, 1425287958, 1425287957, 1354149264, 1354149255, 1354149969, 25728213, 25728215,
        79388166, 80061170, 79388170, 79388183), tn(-1, ['up_s', 276062998], layer=-1), ft(None, [276062972, 'up_s'], name='Bahnstrasse'),
    fu('-1;0', [276062998, 1642030130]),
    fw([1642030130, 11051316855, 11051316854, 2447999423, 11051316853, 2447999425, 13334959387, 926884668, 11051316852, 11051316851,
         926884629]), ft(None, [926884629, 11051316850, 2447999429, 11051316849, 926884731]),
    ft(None, [8004721787, [108.0, 45.2]], name='Hauptstrasse'),
    wy([926884558, 276062974, 11051316835, 11051316836, 276062973, 276062972], highway='residential', name='Bahnstrasse'),
    area_names=[(93.5, -10.0, -1, '')],
    spots=[(24.8, 26.0, -1.3), (67.1, 52.9, -4.6), (84.1, 48.3, -4.6), (100.3, 46.1, -4.7), (108.0, 45.2, -4.7), (86.3, 59.8, -4.8),
        (-19.8, -4.2, -0.1), (30.4, -15.6, -1.0), (67.7, -19.8, -1.6), (90.3, -21.0, -2.7)],
    stop_names=[[68.2, 53.1, 'Langwiesen, Hauptstrasse/Bhf (towards east)', 'bus'],
        [106.4, 40.9, 'Langwiesen, Hauptstrasse/Bhf (east stop)', 'bus']])
S('laufen', 'Laufen', (7.5025, 47.41844), (47.414, 7.496, 47.4235, 7.509), (-78, -280, 154, 326),
    ['8500113', '8572113'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms & Bus Terminal')},
    [('Bahnhofplatz (Station building & Bus A-E)', 0.2, 80.8), ('Bahnhofstrasse (West underpass & lift)', -17.1, 123.6),
     ('Bahnhofplatz South (Bus F/G & Platform 1/2)', -9.9, 8.9), ('Breitenbachstrasse (East underpass ramp)', 42.4, 83.6)],
    nds(('p12-bus-a', 10.5, 70.0), ('p12-bldg', 12.5, 96.0)), wlw(0, 177304956, ref='1;2', uic='8500113'),
    rt(8714051, level=0, uic='8500113', wheelchair='yes'),
    wlw(0, 768570024, 768570028, 768570027, 768570026, 768570025, 1004676353, 1004676354, uic='8572113'),
    wlw(-1, 626586884, 1237567370, 1524027482), nt(13891383275, level='-1;0', wheelchair='yes'), wlw(0, 1524027483, layer=None),
    wu('-1;0', 626586881, 626586882), wd('0;-0.8', 636758331), wdw('0;-0.4', 1460284285), wdw('-0.4;-0.8', 1460284284),
    wdw('-0.8;-1', 1237567371), wd('0;-0.4', 639321929), wuw('-1;0', 626586880), wd('0;-0.3', 1135374905), w0(585512451, 636758329,
        642586321, 642586323, 626586883, 795946550, 1037398601, 1037398602, 1037398603, 1037398604, 1037398605, 1073901996, 1073901997,
        1135374904, 1135374915, 1135444366, 1135444367, 1135444368, 1135444369, 1135444370, 1347748606, 1347748607, 1347748608, 1460284286,
        1460284287, 1460284288), dr(626586878, 626590672, 405718301, 1138356706, 1358040057, 1358040059),
    fw([10584225639, 7175316416, 7175316424, 7175316422, 7175316420, 7175316418, 9269587894, 9269587896],
        [7175316415, 'p12-bus-a', 'p12-bldg'], [10584225638, 10611655011, 7175316415],
        [7175316415, 7175316423, 7175316421, 7175316419, 7175316417, 6049026136, 9269587894], [7175316416, 10584225638],
        [5915423374, 5915423373, 4782312129]), fu('-1;-0.8', [5915423792, 5915423791]),
    fu('-0.8;0', [5915423791, 12553548792, 5915423790, 5915423374]), stp('-0.8;-0.3', [5915423791, 5915440537]),
    stp('-0.3;0', [5915440537, 5915423788]),
    extent_cut=[[-78, 175, -10, 326], [-78, 225, 42, 326], [-78, -120, -45, 95], [68, -280, 154, 55], [18, -280, 68, -120],
        [85, 55, 154, 195]],
    area_names=[(10.0, 127.0, -1, 'Underpass')])
S('lausanne', 'Lausanne', (6.6291, 46.5168), (46.5138, 6.6235, 46.5198, 6.6345), (-335, -110, 330, 240),
    ['8501120', '8592050'], {-2: (-8.6, 'Rue du Simplon'), -1: (-4.8, 'Underpasses'), 0: (0.0, 'Street level')},
    [('Place de la Gare (main entrance)', 10, 38), ('Place de la Gare (west underpass)', -40, 88),
     ('Rue du Simplon (east underpass)', 70, -70, -2), ('Rue du Simplon (west underpass)', -55, -60, -2)],
    dr(1041897644, 1041897645, 1041897646, 1041897647, 1561897395, 313989605, 345760467), wy([3524096453, 3200281824],
        [3200281824, 3473841559], construction='footway', highway='construction', layer=-1, level=-1, opening_date='2026-12-18',
        tunnel='yes'), wy([3524096463, 3524096455, 3524096453], construction='footway', highway='construction', layer=-1,
        opening_date='2026-12-18', tunnel='yes'),
    level_height=4.0, layers=LAYERS_3,
    opens={'date': '2026-12-18',
        'note': 'The passage between the east underpass and the m2 under Place de la Gare is closed for works until 18 December 2026'},
    extent_cut=[[-40, 92, 330, 240]],
    spots=[(-52.3, 91.5, 0.2), (-70.1, 101.8, 0.8), (-111.5, 127.0, 2.2), (-124.4, 134.8, 2.8), (-143.5, 146.4, 3.6), (-186.9, 172.7, 5.9),
        (-205.1, 183.7, 7.2), (-221.7, 193.9, 8.2), (-235.0, 201.9, 9.3), (-252.8, 213.0, 10.6), (-310.7, 247.5, 14.5),
        (-120.5, 114.0, 2.2), (-182.7, 151.4, 5.1), (-231.4, 180.7, 8.3), (-243.5, 188.0, 9.1), (-257.5, 196.5, 10.0),
        (-320.0, 234.0, 14.5)],
    ground=[[-69.8, -56.6, -2], [-54.9, -59.7, -2]],
    stop_names=[[-270, 207, 'Lausanne, gare I', 'bus'], [38, 88, 'Lausanne-Gare (m2)', 'train']],
    notices=[{'from': '2026-09-25', 'until': '2026-12-18',
              'text': 'The underground passage between the station and the m2 is closed until 18 December 2026: '
                      'follow the signs to the m2 on the surface. Step-free to the east underpass: lift of platform 1'}],
    stop_areas=[['8592050', 'Lausanne-Gare (m2)', 47.3, 93.8, 'the east side platform of the m2, where the passage arrives']],
    structures=[[-67.8, -52, -1], [-69.4, -55.3, -1]])
S('lauterbrunnen', 'Lauterbrunnen', (7.90808, 46.59813), (46.5935, 7.901, 46.603, 7.915), (-84, -66, 62, 114),
    ['8507384', '8571318', '8507377'],
    {-2: (-10.2, 'Coach terminal & Parkhaus'), -1: (-4.2, 'Underpasses & Gallery'), 0: (0.0, 'Platforms & Bus'), 1: (3.8, 'BLM Cable car')},
    [('Bahnhofplatz (main entrance)', -25, 51), ('Lauterbrunnen, Bahnhof (PostAuto)', -40, 93), ('BLM Seilbahn (Grütschalp)', -48, 75),
     ('Parkhaus / Coach terminal (CAR)', 37, 84, -2)],
    mvs((3122193885, -28.0, 78.0)), nds(('bus-car', 31.7, 91.5)), wlw(0, 816487390, ref='1', uic='8507384'),
    wlw(0, 230355973, uic='8507384'), wlw(-1, 307155427, 958825970, 1281077920, 910480386, 81971324, 841159068, 842186511, 841159076,
        841159077, 307158672, 307151052, 307151053), wuw('-1;0', 307158322),
    nt(3122193884, 11890714988, 7848512152, 7848512156, 7848512175, highway='elevator', level='-1;0', wheelchair='yes'),
    w0(841159071, 842066906, 910480385, 1239081915, 1447720177, 81698426), wu('-1;0', 841159070, 841159073, 841159079),
    nt(3122193890, highway='elevator', level='-1;0;1', wheelchair='yes'), wu('0;1', 307155425), wlw(1, 1550483136, indoor='yes'),
    wlw(1, 230551213, highway='platform', name='Lauterbrunnen (Seilbahn)', railway=None, uic='8507377'),
    wlw(0, 230551201, 230551219, uic='8571318'), wu('-2;-1', 79511699), nt(8874699830, highway='elevator', level='-2;-1', wheelchair='yes'),
    wlw(-2, 1436133326), wlw(-2, 1436133325, incline=None), wlw(0, 500699043, 307158325, highway='living_street'),
    dr(307165750, 81971328, 307155424, 307155426, 958825969, 842186508, 959085968, 959085966, 307151054, 842186506, 842186507),
    wy([3122359216, 7856982800, 3122359215, 11890712225, 8871977683, 3122359211, 8871977677, 8871977678, 7856982799, 7856977984,
         5299417272, 7856982797, [20.32, 9.75], 3122359216],
        area='yes', level=0, pt='platform', railway='platform', ref='4', train='yes', uic='8507384'), ft(-1, [928130234, 7848512164]),
    fu('-1;0', [3122193887, 3122193883, 3122193882, 11890714982], [7856977982, 8871977686, 7856977981, 11890712225], covered='yes'),
    ft(1, [3122193890, 3122193888], indoor='yes'), fw([3122193890, [-44.0, 82.0], 2390450253], [2390450253, 3064677195]),
    ft(-1, [8874699830, 3122137750], indoor='yes'), ft(-2, [8874699814, 8874699815, 8874699816], ['bus-car', 8874699814]),
    wy([[29.5, 95.0], 'bus-car', [33.6, 88.0]], bus='yes', highway='platform', level=-2, local_ref='CAR', name='Lauterbrunnen, Bahnhof',
        pt='platform', ref='CAR', uic='8571318'),
    level_height=4.0, modes_from_osm=True, extent_cut=[[-84, -66, -34, 48], [30, -66, 62, 16], [-84, 106, -50, 114], [-24, 96, 18, 114]],
    area_names=[(-10, 66, -1, 'Underpass')],
    stop_areas=[['8507377', '1', -68.0, 68.0, 'BLM single-cabin cable car boarding platform W230551213 (ATLAS ref=1 point sits 11 m north inside station building W226984251)']])
S('leimbach', 'Zürich Leimbach', (8.51861, 47.33306), (47.3319, 8.517, 47.3342, 8.5206), (-60, -70, 80, 70),
    ['8503094', '8591061'], {-1: (-3.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Leimbachstrasse (west)', -5, 31), ('Leimbachsteg (Sihl)', 55, -25, -1)],
    wl('0;-0.49', 80951510), wl('-0.49;-1', 540682551), wl(-1, 540682555, 69836850, 608962776, 26208016, 26208024),
    wl('-0.14;-1', 80951509), wl('0;-1', 540275852), wl('-1;0', 1155972701, 110929785), dr(80951503), ft(None,
        [5725291269, 7401119099, 7401119100, 7401119101, 7401119119, 7401119118, 7401119117, 7401119116, 7401119115, 7401119114, 7401119113,
         7401119112, 7401119111, 7401119110, 7401119109, 7401119108, 7401119107, 7401119106, 7401119105, 7401119104, 7401119103, 1265011505]),
    fd('0;-1', [1265011505, 5230296842]),
    layers=LAYERS_3,
    spots=[(32, 6, -5.6), (45, 24, -5.7), (13, -23, -5.6), (-5, -46, -5.4), (25, -9, -6.1), (71, -34, -2.3), (-58, 1, 2.0)])
S('lenzburg', 'Lenzburg', (8.16988, 47.39149), (47.3875, 8.163, 47.3955, 8.1775), (-215, -135, 220, 115),
    ['8502119', '8578736'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (station building)', 38, -51), ('Bahnhofstrasse / Bus station', 95, -91), ('Breitfeldstrasse (north underpass)', 75, 0),
     ('Breitfeldstrasse (east underpass north)', 165, -46), ('Bahnhofstrasse (east underpass south)', 182, -122)],
    wl(-1, 387163504), wt(429388048, bus='yes', uic='8578736'),
    wl('-0.88', 387163499, 387163481, 387163498, 60121510, 165513333, 387163464), wl('-0.88', 387163473, highway='path'),
    wu('-0.88;0', 164630582, highway='path'), wl('-0.88;0', 387163502, 387163466, 387163465), wd('-0.88;0', 387163475, highway='path'),
    wu('-0.88;0', 387163469), wt(165513334, highway='path'), dr(96561844, 1200783845, 1200783844, 387163480, 130894824, 104833177),
    tn('0;-1', [370208617, 1199553006, 3904872758, 1199552895], incline='down'), fu('-1;0', [1199553071, [58.4, 7.7], 3904872818]),
    extent_cut=[[-215, -135, 20, -45], [-215, -45, -125, 10]], area_names=[(52, -15, -1, 'Underpass'), (182, -80, -0.88, 'East underpass')])
S('liestal', 'Liestal', (7.73076, 47.48468), (47.4795, 7.722, 47.49, 7.7395), (-180, -215, 195, 195),
    ['8500023', '8572212', '8503662'], {-1: (-4.9, 'Underpasses'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz (station building)', 50, -9), ('Bahnhofplatz North (Bus L/M & West underpass)', -33, 69),
     ('Bahnhofplatz South (Bus A/B & East underpass)', 92, -50), ('Wiedenhub (West underpass SW)', -92, 39),
     ('Oristalstrasse (East underpass SW)', 81, -141)],
    rt(17816491, 5708315, level=0, uic='8500023'), rt(15570781, level=0, ref='4;5', tram='yes'), wlw(0, 1124087981, 1124087980, 1124087982,
        1124087984, 1124087987, 1124087983, 1124087985, 1124087986, 1124087977, 1124087978, 1124087979, 1313221968, uic='8572212'),
    wlw(0, 1300052846, incline=None), wl(-1, 1017828050, 1075427853, 1047366990, tunnel='yes'),
    wuw('-1;0', 1017828049, 1075427850, 1153144510, 1017828045, 1054071779, 768080657),
    wu('-1;0', 1017828051, 1075427854, 1153144507, 1047366989, 1102711245, 1102711239),
    wd('0;-1', 1300052854, 1300052847, 1300052848, 1017828048), wdw('0;-1', 1300052842, 1032046036), dr(1300052856, 1300052855, 1300052857,
        1336502320, 1357138889, 1357138888, 1246419827, 1357138884, 1357138885, 1357138886, 1152408641, 255399554, 1032052061, 1205357026,
        209364352, 1414500292, 1422642597, 1422642600, 47056397, 171573162, 255399558, 39115830), fd('0;-0.5', [12042020364, 12042020365]),
    ft('-0.5', [12042020365, 12042020366]), fd('-0.5;-1', [12042020366, 12042020367]),
    ft(0, [8589477013, 13899231640, 8589477012, 10727300248, 13843568353, 467697042, 7171436105, 7033174039], name='Oristalstrasse'),
    modes_from_osm=True,
    extent_cut=[[55, 65, 195, 195], [115, -15, 195, 65], [118, -115, 195, -15], [-180, -215, -45, -15], [-45, -215, 35, -120],
        [-180, -15, -118, 15]],
    area_names=[(-54, 48, -1, 'West underpass'), (84, -86, -1, 'East underpass')])
S('locarno', 'Locarno', (8.80253, 46.17241), (46.1695, 8.798, 46.176, 8.8105), (-185, -48, 172, 50),
    ['8505400', '8505470', '8578881', '8594370'], {-2: (-7.3, 'Locarno FART & underpass'), 0: (0.0, 'Platforms, Piazza Stazione & Bus')},
    [('Piazza Stazione (main hall)', -92.1, -20.1), ('Bus Stazione (Bay A)', -114.6, 27.6), ('FART escalator & Bus S', -62.6, 23.6),
     ('Piazza Stazione (Bays B & C)', -159.4, 1.2), ('Via San Gottardo (NE lift & stairs)', 141.1, 36.9),
     ('Via Scazziga Vittore (east)', 122.9, -22.7)],
    nds(('ne_stair_top', 146.5, 37.8)), wlw(0, 238368698, uic='8505400'), wlw(-2, 279457136, uic='8505470'),
    wl('-2;0', 279457132, layer='-2;0'), nt(12157691823, wheelchair='yes'), wlw(0, 1225231817, 1384462203, uic='8578881'),
    wlw(0, 1225225522, 1225225523, uic='8594370'), wl(0, 359235347, 642579727, 854571243, 1006805317, 1006805318, 1076128855, 1076780410,
        1119916517, 1120016777, 1120017638, 1137607719, 1137607720, 1137607721, 1214507783, 1214509863, 1214509864, 1214509865, 1214515048,
        1214515049, 1214520841, 1214520847, 1214531285, 1214531286, 1214531287, 1225225524, 1227518982, 1250343514, 1250343515, 1250343516,
        1300317476, 1422600824, 923507432, 37078706, 56298332, 238368649, 1365884788, 352238316), dr(1516058685, 1516058686, 1076128857,
        1076128860, 1076128859, 1512013644, 1076281380, 1076281381, 1076281383, 556868792, 556868793, 1076281371, 1076281372, 1076281373,
        1288345996, 1288345997, 1433873805, 1433873806, 1433873809), wy([9868656523, 9868656526, 13817511070],
        [9868656530, 9868656529, 13817511067], highway='steps', incline='down', level='0;-2', step_count='43'), fw([9871971794, 9868656530],
        [12157691823, 12089325188], [9869878353, 'ne_stair_top'], [11362294759, 3579889912], [11362294760, 10604177800]),
    wy(['ne_stair_top', 9869878355], highway='steps', incline='down', level='0;-1.16', step_count='25'),
    tn('-1.16;-2', [9869878355, 9869878360], incline='down', layer=-2), tn(-2, [9869878360, 9869878361], layer=-2),
    level_height=3.65, modes_from_osm=True,
    extent_cut=[[147, 41, 172, 50], [20, -48, 172, -32], [-185, 36, -135, 50], [155, -32, 172, -25]],
    area_names=[(125, -10, -2, 'East underpass'), (60, 15, -2, 'Locarno FART'), (-25, 21, -2, 'FART west passage'),
        (142.5, 10.1, -2, 'FART north-east passage'), (-91.5, -12.5, 0, 'Station hall')])
S('lugano', 'Lugano', (8.94654, 46.00542), (46.0005, 8.94, 46.0105, 8.9535), (-70, -200, 110, 250),
    ['8505300', '8505391', '8505380', '8591805'],
    {-4: (-20.0, 'Via Paolo Regazzoni'), -3: (-15.0, 'North lower gallery'), -2: (-7.3, 'North underpass'),
     -1: (-4.8, 'South underpass & FLP'), 0: (0.0, 'Platforms & Piazzale')},
    [('Piazzale della Stazione (main hall)', 47, -40), ('Piazzale della Stazione (north)', 29, 55), ('Via Basilea / Besso (west)', -64, 23),
     ('Stazione Nord (Via San Gottardo)', 1, 195), ('Via Clemente Maraini (Lugano FLP)', 78, -93), ('Funicolare Lugano–Città', 43, -34, -1),
     ('Via Paolo Regazzoni (Besso tunnel east)', 56, 79, -4)],
    wl(0, 1218472932, 1225249298, 1225249299, 1225249300, 1455792291, 1455792292, 1464474924, 1464474925, 1455792294),
    wlw(-1, 1088258655, 1228388961), rt(14487516, area='yes', level=-1), wl(-1, 368921309, ref='11'),
    wl(-1, 1442971912, 1452335360, 1074910256, 1442971913), wlw(0, 122843480, layer=None), wuw('-0.58;0', 368912182, layer=None),
    wlw('-0.58', 1464480891, 1442971919), wuw('-1;-0.58', 1161041707), wuw('-0.58;0', 1464480892), wu('-1;0', 368924524),
    wl(-2, 1455792282, 1455792283, 1455792284, 1455792285, 1455792286, 1456931529, 1456931530),
    wl('-2;0', 619436183, 619436184, 1455792277, 1455792278, 1455792279), nt(13351510933, 13351510934, 13351510935, level='-2;0'),
    wl('-2;-3', 1456931526, 1456931527, 1456931528), wl(-3, 1456931531, 1456931532, 1456931533, 1464474926, 1455792289), wl(-4, 1455792293),
    nt(13351510936, highway=None), wl(0, 1455792290, 1455792295, incline=None), wt(1074910259, 1074910261, wheelchair='yes'), dr(619436182,
        619436179, 619436181, 619436180, 1218472930, 1218472931, 1218472933, 28166072, 28166078, 1088258651, 1442971915, 1442971914,
        302432383, 537252076, 537254008, 426236933, 368921313, 368921310, 28166069, 369100609, 1455792287, 1455792288, 369103181, 369103183,
        369100608, 49866840, 369121973, 369121974), fu('-1;0', [5853556336, 5853654252], [5853556331, 5853654251], layer=-1),
    fw([9972763045, 11290474240], [10054616945, 11290474240], [10056348244, 309367280], [11362512400, 11362512388, 11362512389],
        [11362512390, 11362512391], [13351510951, 11362512390], [9858899633, 9858899632], [9858899637, 11362458946]),
    tn(-1, [309367283, 10056348244], layer=-1),
    tn(-1, [310603375, [45.0, -33.2], [55.0, -35.8]], [310603375, [45.0, -35.5], [55.0, -38.3]]), wy([3727603100, 3727603096, 3727603097],
        highway='steps', incline='down', layer=-1, level='0;-1', step_count='25', tunnel='building_passage', wheelchair='no'),
    tn(-2, [13351510937, 13351510938, 7598038368, 13351510939, 13361842048, 13351510957], layer=-1, name='Tunnel Pedonale di Besso'),
    wy([13351510918, 13351510920], highway='steps', incline='down', level='-3;-4', step_count='30'),
    modes_from_osm=True, extent_cut=[[60, 20, 110, 250], [85, -55, 110, 20], [-70, -200, -32, 0]],
    area_names=[(12, -47, -1, 'South underpass'), (-10, 60, -2, 'Tunnel Pedonale di Besso'), (27, 68, -3, 'North lower gallery')])
S('luzern', 'Luzern', (8.3105, 47.05), (47.046, 8.305, 47.053, 8.3145), (-140, -440, 190, 180),
    ['8505000', '8508450', '8508492'], {-1: (-5.0, 'Lower level'), 0: (0.0, 'Street level'), 1: (5.6, 'Gallery')},
    [('Bahnhofplatz (main hall)', -17, 37), ('Pilatusstrasse', -145, 10), ('Zentralstrasse (south underpass)', -74, -255),
     ('Frohburgstrasse (south underpass)', 94, -126), ('Bahnhofquai (boats)', 40, 140)],
    dr(1460976218, 1460976217, 115823563),
    level_height=4.0, layers=LAYERS_3,
    extent_cut=[[100, -440, 190, -20], [63, -115, 100, -20], [63, -440, 100, -180], [82, -180, 100, -155]],
    area_names=[(0, -205, -1, 'South underpass')], ground=[[75, -25, 0], [130, -19, 0]],
    notices=[{'until': '2026-12-13',
              'text': 'Building works on Bahnhofplatz: several bus lines leave from other stops than usual until '
                      '13 December 2026; lines 11 and 18 end at Pilatusplatz'},
             {'from': '2026-12-13', 'until': '2027-03-01',
              'text': 'New bus network from 13 December 2026: on Bahnhofplatz edge A becomes B and edge B becomes C, '
                      'new edges C to H at the Torbogen and A on Pilatusstrasse'}],
    closed=[{'note': 'New bus stop, in use from 13 December 2026', 'refs': ['C', 'D', 'E', 'F', 'G', 'H'], 'uic': '8508450', 'until': '2026-12-13'},
        {'refs': ['A'], 'remark': 'From 13 December 2026 this bus edge is B; the new edge A is on Pilatusstrasse', 'uic': '8508450'},
        {'refs': ['B'], 'remark': 'From 13 December 2026 this bus edge is C', 'uic': '8508450'}])
S('lyss', 'Lyss', (7.30658, 47.07629), (47.071, 7.2985, 47.082, 7.3145), (-95, -158, 142, 195),
    ['8504414', '8576437', '8582619'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Platforms, Bahnhofstrasse & Bahnhof Ost')},
    [('Bahnhofstrasse (station building & west lift)', -20.5, -20.5), ('Bus terminal (Bays A–D)', -60.7, 49.5),
     ('Busswilstrasse (east lift & stairs)', 36.3, 2.5), ('Bürenstrasse (Bahnhof Ost)', 63.1, -87.4)],
    nds(('west_stair_foot', -10.11, -16.97), ('p23_ramp_portal', -0.27, -9.82), ('p45_ramp_portal', 17.42, -18.01), ('east_jct', 36.3, 2.5),
        ('bus-d', -80.2, 87.1), ('bus-bhf-0', -37.8, -24.5), ('bus-ost-s', 72.2, -84.2), ('bus-ost-n', 110.1, -44.4)),
    rt(14557195, 8254098, 8254097, level=0, train='yes', uic='8504414', wheelchair='yes'),
    wu('-1;0', 252647751, 252647749, 335386267, 137630448), nt(12157691819, layer=None, level='-1;0', wheelchair='yes'),
    nt(4572830988, level='-1;0', wheelchair='yes'), wlw(0, 1529647800, layer=None), w0(163039796, 137630454, 1529647799, 137630447,
        163139717, 163139719, 163139721, 1529647797, 1472414206, 1472414207, 1472414208, 1472414212, 1472393466, 163130477, 335398758,
        335386265, 1492019876, 335386266, 27849745, 23432064), wlw(0, 1065331093, bus='yes', highway='platform', ref='A', uic='8576437'),
    wlw(0, 1065331094, bus='yes', highway='platform', ref='B', uic='8576437'),
    wlw(0, 1065331095, bus='yes', highway='platform', ref='C', uic='8576437'), dr(137630450, 137630451, 252647752, 252647750, 1529647798,
        163139718, 1126283354, 1126283355, 1126283356, 1126283357, 1126283358, 1529709076),
    tn(-1, [1509501923, 2586915524, 2586915522, 'west_stair_foot'], foot='designated', indoor='yes'),
    stp('-1;0', ['west_stair_foot', 1509501925], step_count='21'),
    tn('-1;-0.9', [2586915522, 'p23_ramp_portal'], incline='up', indoor='yes'), fu('-0.9;0', ['p23_ramp_portal', 2586915526]),
    tn('-1;-0.71', [2586915524, 'p45_ramp_portal'], incline='up', indoor='yes'), fu('-0.71;0', ['p45_ramp_portal', 2586915521]),
    tn(-1, [12157691819, [-11.0, -23.0], 'west_stair_foot'], [4572830988, 1509501923], indoor='yes'),
    ft(0, [12157691819, 13942348516], [12157691819, 13942348515], covered='yes'),
    fw([13942348512, 13942348518, 'east_jct', 13942348519, 13942348520], [4572830988, 'east_jct', 1749024447], [1762851049, 3425004967],
        [9783870553, 13673139399], [1748141534, [-44.0, 69.9]], [1762851044, [-48.5, 82.4]], ['bus-d', 13673139397],
        ['bus-bhf-0', 1509501927], ['bus-ost-s', 13509815889], ['bus-ost-n', 13509902716], ['bus-ost-n', 13509902717]),
    wy([[-77.7, 82.7], 'bus-d', [-81.5, 91.0]], bus='yes', highway='platform', level=0, local_ref='D', name='Lyss, Bahnhof', pt='platform',
        ref='D', uic='8576437'), wy([[-37.5, -26.8], 'bus-bhf-0', [-38.5, -20.7]], bus='yes', highway='platform', level=0,
        name='Lyss, Bahnhof', pt='platform', uic='8576437'), wy([[69.5, -86.0], 'bus-ost-s', [75.0, -76.5]],
        [[106.5, -49.5], 'bus-ost-n', [114.5, -38.5]], bus='yes', highway='platform', level=0, name='Lyss, Bahnhof Ost', pt='platform',
        uic='8582619'),
    extent_cut=[[-95, -158, -46, -34], [76, -158, 142, -118], [116, -118, 142, -55], [52, 32, 142, 195], [10, 92, 142, 195],
        [-95, 118, -76, 195]],
    area_names=[(8, -10, -1, 'Underpass')])
S('maennedorf', 'Männedorf', (8.69269, 47.25336), (47.2502, 8.6879, 47.2566, 8.6975), (-130, -100, 135, 100),
    ['8503106', '8576029'], {-1: (-4.3, 'Brunngasse'), 0: (0.0, 'Street level')},
    [('Bus station (Bahnhof)', 30, -35), ('Bahnhofstrasse (station building)', -23.0, -18.2, -0.23),
     ('Brunngasse (south-west)', -10.1, -37.2, -1.1), ('Brunngasse (north-east)', 19.0, 1.5, -0.56)],
    wl('-1.1;-1.05', 208656040), wu('-1.68;-1.1', 144917493), wl('-1.03;-0.23', 513363028), wl('-0.23', 208656042, 208656041),
    wd('-1.23;-1.53', 254428318), wl('-1.05;-1', 1015847264), wl(-1, 1015847253, 117648439), wu('-1;-0.74', 1015847260),
    wu('-0.74;-0.56', 140684333), wu('-0.56;0.55', 22337980), wl('-1;-0.42', 151176065), wl('-0.42;0', 140684331), wl('-0.56;0', 151176212),
    dr(22337978), fu('-1.9;-1.03', [2189322675, 9370121319, 2189322674, 9370087710, 9370121325, 2189322021]),
    ft('-1.03;-1.1', [2189322021, 2189322018, 34091328]),
    level_height=4.0, extent_cut=[[-10, 25, 135, 100], [-30, 32, -10, 100], [-45, 40, -30, 100], [45, -15, 135, 25]],
    area_names=[(3.5, -17.5, -1, 'Brunngasse')],
    spots=[(-23.0, -18.2, -1.0), (-2.3, -32.4, -1.0), (50.0, -50.0, -0.5), (-100.4, 50.0, -4.3), (-120.8, 65.4, -5.8),
        (-125.5, 76.2, -6.5)])
S('marthalen', 'Marthalen', (8.656125, 47.63092), (47.6275, 8.651, 47.6345, 8.6615), (-55, -118, 48, 145),
    ['8506048', '8506875'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus station (bays A–C)', 4.0, 62.2, -1), ('East underpass (P+R / village path)', 5.6, 47.1, -1),
     ('West underpass (Bahnweg)', -24.8, 47.6, -1), ('Ruedelfingerstrasse (north underpass)', -14.7, 128.9, -1)],
    wl(-1, 313881371, 313881364, 398882396, 48011488, 692806829, 692806830, 692806831, 692806832, 692806833, 692806834, 1536590242,
        259265902, 692806828, 414226308, 314110602, 314110601), wu('-1;0', 313881365, 313881374), wl(0, 1158781234),
    wl(0, 313881363, 313881368, access=None), dr(313881367, 313881369, 1536590243, 398882389),
    fu('-1;0', [2646240422, 4016184432], [3199225619, 4016184429]), fw([4016184432, 3199225604], [4016184429, 2646240410, 10776263832]),
    ft(-1, [3199225614, 3199225619]))
S('martigny', 'Martigny', (7.07936, 46.10593), (46.1015, 7.0715, 46.1105, 7.0875), (-250, -82, 295, 72),
    ['8501500', '8501292'], {-1: (-4.2, 'Underpasses & North Access'), 0: (0.0, 'Platforms & Place de la Gare')},
    [('Place de la Gare (station building)', -32, -19), ('Martigny, gare (Bus)', 41, -48),
     ('North underpass (Rue des Bonnes Luites)', -29, 48, -1), ('West underpass (Rue de la Maladière)', -153, -17)],
    nds(('c_p23_portal', -25.4, 14.5), ('e_p1_portal', 39.3, -2.1), ('e_p23_portal', 72.5, 15.1)),
    rt(7636616, 13873408, level=0, uic='8501500', wheelchair='yes'), rt(14390996, level=0, wheelchair='yes'),
    rt(20036257, level=0, ref='40;41', uic='8501500', wheelchair='yes'), w0(441213528, 870831478, 1328813870, 1328813871, 1328813872,
        1328813873, 962584567, 962584568, 1019091570, 1020220013, 1020220014, 1327633650, 1327633651, 962584561, 962584563),
    wlw(0, 451328731, uic='8501292'),
    wlw(-1, 95068686, 1240264541, 285007467, 285007468, 95068685, 1490192340, 1205183822, 301152481, 1280011180, 531062022, 1020220018),
    nt(11522983755, level='-1;0', wheelchair='yes'), wu('-1;0', 284998465, 531050645, 1081670345, 531062020), wuw('-1;-0.6', 531050644),
    wuw('-0.6;0', 531050642), wu('-0.6;0', 1081670350), wdw('0;-1', 1532329914), dr(284998463, 1205183824, 1205183826, 993734569, 993734574,
        1280011179, 443051982, 988497746, 988497745, 1020220019, 1065075954, 285007468, 95068685, 531062022, 1020220018),
    ft(0, [[-32.2, -5.5], 11522983755, [-32.2, -18.5]], indoor='yes'),
    tn('-1;-0.84', [2886972746, 'c_p23_portal'], covered='yes', incline='up'), fu('-0.84;0', ['c_p23_portal', 2886972743], covered='yes'),
    tn('-1;-0.6', [11169393883, 'e_p1_portal'], incline='up'), fu('-0.6;0', ['e_p1_portal', 11169393885]),
    tn('-1;-0.62', [9913768515, 'e_p23_portal'], incline='up'), fu('-0.62;0', ['e_p23_portal', 9913768516]),
    ft(-1, [1276260745, 2887034142], [9181017913, 9181017896], [9181017913, 9409612557]),
    fw([9409612453, 2886972710, [-75.0, -6.5], 13424505905]), wy([12282723828, [25.8, -70.2], [42.0, -64.7], 3271333464, [57.6, -57.1]],
        bus='yes', highway='platform', level=0, name='Martigny, gare', pt='platform', uic='8501292'),
    extent_cut=[[-250, -82, -85, -32], [85, -82, 295, -22], [-250, 56, -155, 72], [105, 58, 295, 72]],
    area_names=[(-31, 12, -1, 'Main underpass'), (55, 6, -1, 'East underpass'), (-25, -22, 0, 'Place de la Gare')],
    skip_edges=[['8501500', 15.0, -9.4, 'ATLAS edge 57 sits at track 50 buffer stop N1257140753 with no OSM platform, no SBB BehiG kerb, no AV Bahnsteig, and no scheduled departures'],
        ['8501500', 15.7, -17.1,
         'ATLAS edge 58 sits at siding 58 / yard 59 buffer stops (W148518450/W284998432) with no OSM platform, '
         'no SBB BehiG kerb, no AV Bahnsteig, and no scheduled departures']])
S('meilen', 'Meilen', (8.64452, 47.26975), (47.2669, 8.6403, 47.2726, 8.6488), (-195, -75, 150, 95),
    ['8503104', '8576080'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Dorfstrasse)', 0, -34), ('Dorfstrasse (underpass)', -52.2, -4.5), ('North side (underpass)', -30.5, 43.8),
     ('Dorfstrasse (path to the underpass)', -65.6, 2.1, -0.29), ('Kirchgasse (west underpass)', -185.1, 72.8),
     ('Obere Kirchgasse (west underpass)', -173.5, 88.1)],
    wl('-0.85', 60080361), wu('-0.85;-0.35', 679292420), wl(-1, 86985398, 148116995), wl('-1;0', 86985400, 230941449, 230941448),
    dr(30715517, 808108178, 105582135, 60080070, 86985597, 695885494), tn(-1, [339703372, 3903058288], layer=-1),
    tn('-1;-0.85', [3903058288, 3903058287, 3903058286], incline='up', layer=-1),
    level_height=4.0, extent_cut=[[-140, 70, 150, 95], [-195, -75, -90, -40]],
    area_names=[(-41.5, 18.5, -1, 'Underpass'), (-168, 75, -1, 'West underpass')],
    spots=[(-52.2, -4.5, -0.7), (-30.5, 43.8, 0.1), (-65.6, 15.1, -0.6), (-11.8, 66.9, 3.4), (-100, -20, -1.4), (-185.1, 72.8, -0.7),
        (-173.5, 88.1, -0.4)],
    ground=[[0, -34, 0], [30, -45, 0], [60, -62, 0], [-50, -20, 0]])
S('mendrisio', 'Mendrisio', (8.97838, 45.86919), (45.8645, 8.9735, 45.874, 8.9835), (-110, -130, 145, 145),
    ['8505305', '8575573'], {-1: (-4.1, 'Underpasses & USI plaza'), 0: (0.0, 'Platforms, Bus & Forecourt')},
    [('Via Stefano Franscini (station building)', 40.4, -11.8), ('Bus terminal (Bays A & B)', 60.9, 26.1),
     ('Via Stefano Franscini South (south underpass)', 15.1, -39.6),
     ('Via Flora Ruchat-Roncati (SUPSI / south underpass west)', -42.3, 1.1),
     ('Via Flora Ruchat-Roncati (north underpass & lift)', 16.6, 66.5), ('USI Campus plaza (north underpass west)', 7.7, 74.2, -1)],
    nds(('sw_ramp_turn', -54.0, -17.0)), wlw(-1, 238181229, 1018286869, 1018286868, 1018286866, 216087541, 1178313743),
    wuw('-1;0', 611757087, 611757088), wu('-1;0', 611757089, 611757090, 308796622, 611765469, 611757082, 611757081, 620116177),
    wlw(-1, 1178313742, area='yes', highway='pedestrian'), wd('0;-1', 1178313745), nt(10946221711, level='-1;0', wheelchair='yes'),
    w0(1178313744), wlw(0, 886480654, 625401851, 216087521, highway='footway'), wlw(0, 1225364253, 1225364252, uic='8575573'), wl(0,
        308796623, 320666152, 320666153, 320666154, 320666155, 320666156, 320666157, 320667252, 377703611, 459453393, 459623870, 620116176,
        642567175, 642567176, 642567177, 642567178, 642567179, 642567180, 975285316, 1120022099, 1120022100, 1120022101, 1120022102,
        1216054932, 1216054933, 1346341538, 43457873), dr(173912815, 1018286867, 173061247, 1178313746),
    wy([[-67.4, -98.6], 1846603377, 3213315337, 5791831807, 1846603408, [75.1, 63.9], [78.1, 61.2], 5791831813,
        3025589389, 5791831812, 3213315338, 5905047713, 5791831811, 5791831808, 5791831810, 1846603407, 1846603385,
        2461962988, 2461962982, 5791831809, [-65.0, -101.1], [-67.4, -98.6]],
        area='yes', level=0, pt='platform', railway='platform', ref='1', shelter='yes', train='yes', uic='8505305'),
    fu('-1;0', [2460340233, [-0.5, -33.6], [-5.5, -34.5], [-6.3, -36.0], [4.7, -45.2], 3140706240], covered='yes'),
    fu('-1;-0.51', [9392224593, [-41.0, -4.5], 'sw_ramp_turn']), fu('-0.51;0', ['sw_ramp_turn', [-52.0, -18.5], [-43.0, -6.5], 9392224592]),
    stp('-1;0', [9392224593, [-36.2, 2.5], [-30.7, 8.9], 8243003385]), ft(-1, [10946221711, 10163803690]),
    fw([9393632378, 11363549156], [9393632378, 11363549154], [9391974642, 11363549155], [9391974642, 11363549153]),
    credits=['© swisstopo', 'Misurazione ufficiale Cantone Ticino'], modes_from_osm=True,
    extent_cut=[[-110, 45, -45, 145], [-110, -130, -68, -22], [60, -130, 145, 10], [130, 10, 145, 92]],
    area_names=[(-14, -21, -1, 'South underpass'), (33, 34, -1, 'North underpass'), (0, 88, -1, 'USI Campus plaza'),
        (40, -5, 0, 'Station forecourt')])
S('moehlin', 'Möhlin', (7.83353, 47.56189), (47.558, 7.8265, 47.566, 7.8405), (-190, -76, 222, 102),
    ['8500302', '8572313'], {-1: (-3.4, 'Underpasses & Hintere Dammstrasse'), 0: (0.0, 'Platforms & Bus Terminal')},
    [('Bahnhofplatz (Bus A-C & underpass)', -25.5, -33.4), ('Bahnhofplatz (Station building & stairs)', 21.0, -12.5),
     ('Hintere Dammstrasse (South stairs)', -17.4, -52.1, -1), ('Dammstrasse (East underpass)', 211.3, 62.5, -1)],
    nds(('p1-w', 16.0, -5.5), ('p1-e', 58.7, 11.5), ('st-bldg-door', 21.0, -12.5)), wlw(0, 183204018, uic='8500302'),
    wlw(0, 831863400, 831863395, 831863394, uic='8572313'), wlw(0, 642558084, 642558087, layer=None),
    wlw(0, 642558086, highway='footway', incline=None), w0(642558085),
    wlw(-1, 639335261, 183204004, 183204003, 33042264, 1464424452, 593164034, 625248788, 45442763, 593164026),
    wdw('0;-1', 639335258, 639335260), wd('0;-1', 639335259, 639335262, 128635095), wuw('-1;0', 183204002), wu('-1;0', 639335257),
    dr(183208292, 123806213, 123806208),
    wy([[-55.2, -29.5], [-34.9, -21.9], [-0.1, -8.8], [19.6, -1.4], [30.5, 2.7], [48.4, 9.5], [74.2, 19.2], [75.1, 16.8], [55.2, 9.4],
         [52.0, 8.1], [38.7, 3.1], [29.8, -0.2], [29.6, 0.3], [25.2, -1.4], [25.4, -1.9], [14.7, -5.9], [14.6, -5.5], [8.8, -7.6],
         [0.0, -11.0], [-39.8, -25.9], [-54.5, -31.5], [-55.2, -29.5]],
        area='yes', level=0, pt='platform', railway='platform', ref='1', uic='8500302'),
    fw([6024496275, 'p1-w'], [6024496272, 'p1-e'], [7766339526, 6024496275, 'st-bldg-door', 7766338036], [7766339526, 6048818355]),
    ft(0, [7766339526, 7766339511, 7766339512, 7766339525], covered='yes'),
    wy([6024496272, 7766338015, 7766338036], highway='residential', level=0, name='Dammstrasse'),
    wy([578070290, 578070300, 1423673676, 6024496272], highway='residential', incline='up', level='-1;0', name='Dammstrasse'),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Aargau'],
    extent_cut=[[-190, 22, -45, 102], [-45, 58, 95, 102], [40, -76, 222, -37], [125, -37, 222, 8], [160, 8, 222, 35]],
    area_names=[(2.0, -7.0, -1, 'Underpass'), (207.8, 79.6, -1, 'East underpass & Hintere Dammstrasse')])
S('montreux', 'Montreux', (6.9109, 46.43603), (46.4315, 6.904, 46.4405, 6.9175), (-150, -265, 110, 145),
    ['8501300', '8593929', '8593928', '8593944', '8593938'],
    {-1: (-11.2, 'Grand-Rue'), 0: (0.0, 'Avenue des Alpes'), 1: (4.2, 'Main underpass'), 2: (8.4, 'Platforms & Vernex-Dessus'),
     3: (13.2, 'Rue de la Gare (stairs)'), 4: (22.2, 'Rue de la Gare (Bus F/G)')},
    [('Avenue des Alpes (main hall)', -60, 9), ('Grand-Rue (Escaliers de la Gare)', -126, -9, -1),
     ('Grand-Rue (public lift)', -78, -126, -1), ('Vernex-Dessus (north platforms)', -55, 121, 2),
     ('Rue de la Gare (east stairs)', -26, 75, 3), ('Rue de la Gare (Bus F)', 68, 3, 4)],
    wl(-1, 32645770, 616876087, 1101802872, 567419363, 864949569, 864949570, 1195299824, 1101927881, 1216864269, 1216864270),
    wlw('-1;0', 1101927882), w0(1101927884), wl('-1;0', 527896004, 532566072), wl('-1;-0.26', 864949572), wl('-0.26;0', 1195299823), wl(0,
        1099691301, 1095311628, 1095311875, 1351221232, 1099691302, 1099691303, 1099691305, 1136695230, 42777409, 864668683, 1351221233,
        1351221234, 1216864266, 1216864268, 864668672, 864668678, 1099691304, 1269076497), wl('0;0.5', 1269076498), wl('0.5;1', 1269076501),
    wl(1, 864668688, 244198674, 616876076, 616876078), nt(8062048547, 8062048555, level='0;2'), nt(12675510732, highway=None),
    wlw('1;1.32', 861088333), wlw('1.32', 861088334), wlw('1.32;2', 861088327), wl('1.32;2', 532555229),
    wl('1;2', 244198677, 616876075, 616876077), wdw('1;0', 1222357659, highway='footway'), wl(2, 616876074, 861088329, 996489706, 996489707,
        1222357658, 1222357660, 532555231, 861088337, 1493612666, 1493612667, 1343439191, 1343454979, 1216864267), wu('2;3', 532555827),
    wlw(3, 1493612665), wuw('2;3', 1343454980),
    wl(4, 918845487, 922360781, 1343454981, 1343454982, 1554690294, 1343454988, 1554690295, 1493612668), dr(1101927885, 996489710,
        864949555, 1493612669, 1343439210, 1343454978, 1343454985, 1343454986, 1343454983, 1343454984, 1343439208, 1343439206, 1343439209,
        1343439211, 1343439212, 1343439213, 1343454975, 1343454976, 1343454977, 1343454989, 1343488846, 1343488845, 385816406, 33140139,
        33140144, 460376541, 460376542, 33140136, 33140123, 33140126, 33140122, 460376539, 567419365, 616888133, 1343454995, 1341923727,
        136543586, 243336596, 243336603, 616876085, 616876086, 293796929, 30786771, 32448626, 918845486, 30786761, 244198645, 244198649,
        1368613577),
    ft(-1, [11275468943, 11275468944, 11275468946, 11275468945, 367014167], [273431669, 10083616708, 5167648712], name='Grand-Rue'),
    ft(-1, [10083616696, 5461817244], covered='yes'), fw([11275468937, 10067161357], [11275468941, 8062048585]),
    ft(2, [[-12.2, 44.7], [-8.5, 45.6]]), fu('3;4',
        [12430602820, 12430602821, 12430602822, 12430602823, 12430602824, 12430602825, 12430602826, 12430602838, 12430602827, 12430602828,
         12430602829, 12430602835],
        name='Rue de la Gare'),
    ft(4, [12430602835, 12430602834, 12430602830, 12430602831, 12430602832, 12430602833], name='Rue de la Gare'),
    ft('2.86', [12430602836, 12430602814]), fd('2.86;2.35', [12430602814, 12430445956, 12430602808, 12430445955, 12430445954, 12430445953]),
    level_height=4.2, extent_cut=[[102, -265, 110, 145], [-150, -265, -90, -140], [75, -265, 110, -45]],
    area_names=[(-27, 21, 1, 'Main underpass'), (-68, 108, 1, 'North underpass')])
S('morges', 'Morges', (6.4942, 46.51152), (46.507, 6.4865, 46.516, 6.502), (-175, -182, 188, 134),
    ['8501037', '8570084'], {-1: (-2.9, 'Rue de la Gare underpass'), 0: (0.0, 'Place de la Gare & Main underpass'), 1: (3.8, 'Platforms')},
    [('Place de la Gare (main underpass)', 17.0, -46.1), ('Place de la Gare (bus station)', 25.0, -75.0),
     ('Rue de la Gare (west underpass)', -84.4, -32.6, -1), ('Avenue de Marcelin (north-west)', -85.6, -14.1),
     ('Promenade de Castellane (north-east)', 156.2, 80.9)],
    nds(('p1_sw_k', -164.2, -173.9), ('p1_sw_b', -161.7, -176.4), ('p1_ne_k', 144.9, 103.4), ('p1_ne_b', 146.9, 100.8),
        ('p1_lift', 3.9, -25.8)), rt(13056895, 13056896, level=1), wl(1, 23395810, local_ref='4;5;6'),
    wl(1, 642563708, 642563709, 642563710, 642563711, 642563712, 642563713, 949650076, 1368950527), wl(0, 23395812, 447497878, 447497879,
        133957118, 86636041, 1368950528, 1368950534, 987367107, 1083908129, 1083908135, 1083908138, 1083908139, 1417408444, 86636024,
        949650075, 1315235830, 1315235831, 1170456399, 1055049202, 812699304, 959806489, 959806495, 778025269),
    nt(4446046268, level='0;1', wheelchair='yes'), wd('0;1', 86636025, 86636042, 961374375), wuw('0;1', 1447699896, 1447699897, 1368950524),
    wu('0;1', 1368950526), wdw('0;1', 1293587206),
    wl(-1, 927629715, 927629710, 927629714, 1368950531, 1393361229, 846298441, 1393361227, 1393361228),
    wu('-1;1', 23386351, 1368930532, 32858552), wu('-1;0', 86636045), wdw('-1;0', 846298443, 949650077),
    nt(7261229391, 10878182533, highway=None), nt(12526599442, entrance=None), dr(86759711, 1368950535, 925814082, 1091143104, 95758202,
        1548227801, 1548227802, 1548227803, 1548227804, 1548227805, 95758169, 110966279, 1362009748, 1362009749, 1362009750, 297646400,
        1443634557, 110956143, 23395349, 1444465392, 1315225669, 1444465395, 369410344, 1443634558, 1315225667, 1315225668, 1444465393,
        846298439, 1093533543, 458980770, 846298442, 36918918, 297428344, 23409784),
    wy(['p1_sw_b', 'p1_sw_k', 12574306586, 12574306585, 'p1_ne_k', 'p1_ne_b', 1007592546, 1009249279, 'p1_lift', 1007592513, 12677977415,
         1007592450, 12574306584, 1265252003, 'p1_sw_b'],
        area='yes', level=1, local_ref='1', pt='platform', railway='platform', shelter='yes', train='yes'), ft(1, [4446046268, 'p1_lift']),
    tn(-1, [14081324841, 1007592836, 12174107392, 9467376255, 12897984718]), fw([8591934030, 9694790629, 9694790628],
        [8809132935, 11836671050, 8791416180], [12174107386, 12174107390], [12174107391, 12174107387], [12173966406, 9694790630]),
    fd('-1;0', [9694790628, 14081324840, 14081324856, 14081324841]),
    level_height=3.8, extent_cut=[[-175, 25, -15, 134], [-175, -35, -105, 25], [70, -182, 188, -60], [115, -60, 188, 25]],
    area_names=[(0, -25, 0, 'Main underpass'), (-60, -53, -1, 'Rue de la Gare underpass')])
S('muensingen', 'Münsingen', (7.55916, 46.87373), (46.8682, 7.5512, 46.8792, 7.5672), (-62, -225, 92, 240),
    ['8507006', '8571620', '8506906'], {-1: (-3.75, 'Underpasses & Velostation'), 0: (0.0, 'Platforms, Bahnhofplatz & Dorfmatt')},
    [('Bahnhofplatz (station building & east ramp)', 29.0, -10.9), ('Bahnhofplatz (bus terminal A–E)', 42.4, -92.1),
     ('Dorfmatt (west elevator & bus stop)', -24.7, -35.5), ('Bahnhofplatz Nord (north underpass east)', 36.6, 30.3),
     ('Dorfmattweg Nord (north underpass west)', -45.1, 38.5)],
    wlw(0, 158228405, ref='1', train='yes', uic='8507006'), rt(8494738, level=0, ref='2;3', train='yes', uic='8507006', wheelchair='yes'),
    wlw(-1, 28881307, 613257994, 1377579214, 1377579216, 28920029, indoor='yes', tunnel='yes'), wlw(-1, 1377601118),
    wu('-1;0', 613257996, 613258006, 1377579213, 613258009, layer=None), wuw('-1;0', 32349905, 613258005), wdw('0;-1', 28881306),
    wu('-0.87;0', 613258008, layer=None), wlw('-0.73', 1377591197), wu('-0.73;0', 1377591196), w0(1377597477, 613257992, 1524767014,
        158228359, 1480141437, 1377579215, 1377590380, 295677934, 295677935, 1458112434, 1090532027, 1467482738, 939299112, 613269744,
        642556389, 642556390), wlw(0, 737332605, access=None), wlw(0, 1524767015, covered='yes'),
    wlw(0, 1480141436, bus='yes', uic='8506906'), wlw(0, 223891276, bus='yes', local_ref=None, ref='A', uic='8571620'),
    wlw(0, 223891275, bus='yes', local_ref=None, ref='B', uic='8571620'),
    wlw(0, 223891280, bus='yes', local_ref=None, ref='C', uic='8571620'),
    wlw(0, 223891279, bus='yes', local_ref=None, ref='D', uic='8571620'),
    wlw(0, 223891278, bus='yes', local_ref=None, ref='E', uic='8571620'),
    nt(13585958513, bus='yes', level=0, uic='8571620', wheelchair='yes'),
    nt(14382178815, bus='yes', level=0, local_ref=None, ref='F', uic='8571620', wheelchair='yes'), dr(1377597476, 1377597054, 28920030,
        28920031, 887786900, 415757596, 415814488, 1309970576, 1309970577, 252545206, 1441682966, 1441682967, 1538965858, 223375027,
        470056223, 925961068), fw([12755446661, 12755446662, 12755446664], [317908022, 1704578070],
        [13897623022, 13585958513, 6184021338, 2327413523, 2327413518, 2327413543, 2327413532, 2327413516], [2327413520, 6184021340],
        [2327413534, 2327413526], [2327413514, 2327413515], [2327413530, 2327413544], [2327413517, 2327413525], [13897623022, 283128172]),
    fd('0;-1', [12755446664, 12755446665, 12755446666, 12755446667, 12755446668, 12755455291]), fd('0;-0.87', [1704578070, 5803111522]),
    fd('-0.87;-1', [5803111522, 317908023]), fu('-1;-0.73', [317908024, 12755428152]),
    fu('-0.73;0', [12755428152, 9986817586, 9986817587, 9986817588]), ft(0,
        [317908022, 317464772, 10668955, 364146995, 3938555091, 8593157538, 8687901448, 317465565, 283128172, 8504492166, 6184021340,
         2327413526, 2327413515, 2327413544, 2327413537, 2327413525, 223322568, 14382178815, 8593126109],
        name='Bahnhofplatz'),
    extent_cut=[[-5, 125, 92, 240], [32, 55, 92, 240], [-62, 55, -45, 240], [-62, -225, -35, -70], [65, -70, 92, 55]],
    area_names=[(4, -18, -1, 'South underpass'), (-6, 35, -1, 'North underpass')])
S('muri-ag', 'Muri AG', (8.33989, 47.27679), (47.2713, 8.3318, 47.2823, 8.3478), (-72, -94, 78, 98),
    ['8502215', '8572744'], {-1: (-3.8, 'Underpass & Eggstrasse'), 0: (0.0, 'Platforms & Bahnhofstrasse')},
    [('Bahnhofstrasse (main entrance & NW bus)', -35.1, -6.1), ('Bahnhofgebäude (Bahnhofstrasse 14)', -15.5, -18.5),
     ('Bahnhofstrasse (SE bus stop)', -13.1, -45.5), ('Eggstrasse (east underpass)', 12.1, 25.3, -1)],
    nds(('bus-se', -13.1, -45.5), ('bus-nw-n', -35.1, -6.1), ('bus-nw-s', -34.8, -10.0), ('bhf-mid', -19.5, -26.8), ('bhf-se', -6.0, -44.5),
        ('bldg-door', -15.5, -18.5)), wlw(-1, 105644004, indoor='yes', tunnel='yes'), wlw(-1, 105644039, name='Eggstrasse'),
    wuw('-1;0', 82761747), wu('-1;0', 82761782, 82761790), wdw('0;-1', 639341127, layer=None),
    w0(82761806, 642559425, 642559426, 1490465754, 1490465755, 1490465756, 1552618406, 1552618407, 1552618408, 1552618409, 1552618410),
    dr(1254890321, 82761768, 105611806, 171568634, 1550766908, 82761833, 105643890, 760890345),
    wy([[46.4, -78.2], 11665343238, 11665343239, [-59.5, 61.4], [-62.0, 59.5], 14104945508, 14104945507, 14104945509,
        14104945506, 2161025271, 12914945664, 2161025265, 2300492354, 2300492351, 14104945505, [43.5, -80.4],
        [46.4, -78.2]],
        area='yes', level=0, pt='platform', railway='platform', ref='1', train='yes', uic='8502215'),
    fw([6048827375, [-11.9, 19.0], 6048827377], [6048827376, [-6.3, 23.1], 6048827378]), wy([7108559559, 'bus-se', 7108559558],
        [738588209, 'bus-nw-s'], bus='yes', highway='platform', level=0, name='Muri Bahnhof', pt='platform', uic='8572744'), ft(0,
        ['bus-nw-s', 7108559559], [738588209, 'bhf-mid', 'bhf-se', 738588170], [963459410, [-27.0, -14.0], 'bhf-mid'],
        ['bhf-mid', 'bldg-door', [-27.0, -14.0]], ['bus-se', 'bhf-se'], name='Bahnhofstrasse'),
    wyh([963459517, 14104945619, 6048827375, 6048827377, 963459582, 963459508, 14104945621, 963459492, 6048827378, 14104945620, 14104945622,
         6048827376, 963459463, 14104945623, 963459550, 963459517],
        {'area': 'yes', 'level': '0', 'public_transport': 'platform', 'railway': 'platform', 'ref': '3;4', 'shelter': 'yes', 'train': 'yes', 'uic_ref': '8502215'},
        [[[-25.3, 40.4], [4.96, 0.44], [6.94, 1.92], [-23.4, 41.8], [-25.3, 40.4]]]),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Aargau'],
    extent_cut=[[-72, -94, -30, -35], [25, 38, 78, 98], [-15, 72, 25, 98], [48, -10, 78, 38]], area_names=[(-6, 6, -1, 'Underpass')])
S('murten', 'Murten/Morat', (7.11536, 46.92521), (46.9197, 7.1074, 46.9307, 7.1234), (-185, -120, 92, 85),
    ['8504128', '8577891'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofgebäude / Bahnhofplatz (main entrance)', -6.0, 21.8), ('Bahnhofstrasse (north underpass)', 5.6, 45.1),
     ('Bahnhofstrasse Ost (Platform 1)', 86.8, 68.1), ('Alte Freiburgstrasse (Platform 4)', -2.9, -22.9),
     ('Bahnhofstrasse West (Bus B)', -53.2, 15.3)],
    wlw(0, 28100863, highway='footway', pt=None, railway=None), wlw(0, 28100862, train='yes', uic='8504128'),
    wlw(-1, 639342491, indoor='yes', tunnel='yes'), wt(639342494, 1214503235, 639342495, 1217989703, wheelchair='yes'),
    wlw('-0.5', 1305685533), w0(1122857318, 1214504149, 1305685534, 1122857317, 1305685535, 1305685536, 1214503236, 1214503237, 1177100798,
        639342498, 1081246835, 1333774376, 1075035131, 1081246834, 1333774377, 642559099, 639342489, 1087485327, 1333776397, 1463770473,
        1087485328, 1463741367, 1122856725, 1333774375), wl(0, 639342500), dr(32017626),
    wy([[88.05, 69.35], [56.26, 49.09], [37.23, 36.79], [12.1, 20.99], [-8.54, 7.67], [-33.92, -8.74], [-35.16, -6.72], [-24.69, 0.0],
         [-20.29, 2.82], [-21.36, 4.71], [26.64, 36.41], [25.67, 37.93], [39.74, 46.99], [41.27, 44.58], [82.81, 69.41], [86.81, 71.77],
         [88.05, 69.35]],
        area='yes', level=0, name='Murten/Morat', pt='platform', railway='platform', ref='1', train='yes', uic='8504128'),
    wy([1958407224, 1958407219, 1958407221, 1958407225, 1958407230, 1958407233, 359125856, 6024546159, 9859858237, [40.2, 11.1],
         [29.7, 4.3], [-2.5, -16.5], 9859858235, 9859858236, 359125854, 1958407224],
        area='yes', level=0, name='Murten/Morat', pt='platform', railway='platform', ref='4', shelter='no', train='yes', uic='8504128'),
    fw([9859858235, [-4.4, -17.0], [20.9, -0.65], [29.35, 4.95], [40.2, 11.6], 9859858237]),
    credits=['© swisstopo', 'Mensuration officielle Canton de Fribourg'], area_names=[(22.8, 14.9, -1, 'Underpass')])
S('muttenz', 'Muttenz', (7.64745, 47.53395), (47.529, 7.638, 47.539, 7.657), (-112, -92, 160, 48),
    ['8500020', '8578193'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofstrasse (station building)', 48, -46), ('Bahnhofplatz East (underpass ramp)', 63, -55), ('Bus terminal (Bays A–D)', 27, -53)],
    wlw(0, 102414425, area='yes', uic='8500020'), rt(5652893, 18004999, level=0, uic='8500020', wheelchair='yes'),
    wlw(0, 382686155, local_ref='A', ref='A', uic='8578193'), wlw(0, 379895801, local_ref='B', ref='B', uic='8578193'),
    wlw(0, 688685843, local_ref='C', ref='C', uic='8578193'), wlw(0, 1148828883, local_ref='D', ref='D', uic='8578193'),
    wlw(-1, 1313099232, tunnel='yes'), wu('-1;0', 379504067, 1006455484, 1313173997), wuw('-1;0', 379504075, 379504068),
    wu('-0.71;0', 1313173991), wlw(0, 639341128, highway='footway'),
    dr(1304263088, 1304263090, 639341130, 639341134, 639341135, 1313173999), fu('-1;-0.71', [12078438800, 12154900410]),
    fu('-0.71;0', [12154900410, 12154900409, 12154900408, 12154900407]),
    extent_cut=[[0, 18, 160, 48], [60, -8, 160, 18], [-112, -92, -32, -30]], area_names=[(75, -40, -1, 'Underpass')])
S('naenikon', 'Nänikon-Greifensee', (8.68513, 47.37002), (47.3668, 8.6803, 47.3732, 8.6899), (-130, -135, 160, 110),
    ['8503126', '8507906'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Bahnhof)', 97, -50), ('Stationsstrasse (underpass, south-west)', 63.9, -125.3, -0.61),
     ('Stationsstrasse (underpass, north-east)', 146.8, -75.7, -0.14), ('Greifenseestrasse', -91.9, 41.1, -1.33)],
    wl(-1, 49186119, 576990878, 576990875), wd('-0.58;-1', 576990876), wl('-1;-0.17', 576990880), wu('-1;-0.25', 37641824),
    wl('-1;0', 52171472), wd('0;-1', 124470386), wd('-1.16;-0.84', 77339893), wl('-0.72;-0.45', 77339894), wl('-0.45;0', 550410186),
    wl(0, 77339839, 28526222), dr(45961541, 77339840, 28876899, 4962740),
    wy([585266052, 312796775, 9517462092, 312796776, 9517462075, 312796777, 9517462089, 312796778, 312796779, 1385427493, 1385427487,
         312796780, 312796781, 312793019, 1385427449, 312799245, 1385427438, 1385427437, 910347393],
        foot='designated', highway='path', incline='down', level='-1.25;-0.67', path='sidewalk'),
    wy([910347393, 1385427432, 292805374, 910352368], foot='designated', highway='path', incline='down', layer=-1, level='-1.33;-1.25',
        path='sidewalk', tunnel='yes'), wy([910352368, 317431253, 1385427423, 292806142, 1385427417, 1385427401, 3110400689],
        foot='designated', highway='path', incline='down', level='-1.48;-1.33', path='sidewalk'), fw([317430327, 910347398]),
    fd('-0.45;0', [910347398, 6478409551, 910347400, 1385427428, 910348105]), fd('-1.25;-0.45',
        [910348105, 6478409552, 6478409553, 910348106, 910348107, 910347401, 6478409555, 6478409554, 910347402, 910353070, 6478409556,
         910347393]),
    level_height=4.0, extent_cut=[[40, 0, 160, 110], [-20, 50, 40, 110], [-60, 95, -20, 110], [-130, -135, 40, -60]],
    spots=[(-70.4, 91.3, -3.1), (146.8, -75.7, -0.9), (79.4, -123.1, -1.3)], ground=[[71.4, -31.9, 0], [116.5, -68.9, 0]])
S('neuchatel', 'Neuchâtel', (6.93578, 46.99703), (46.9935, 6.929, 47.001, 6.943), (-195, -120, 200, 110),
    ['8504221', '8530791', '8571849', '8579625'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level'), 1: (6.5, 'East footbridge')},
    [('Place de la Gare (station hall)', 4, -47), ('Place de la Gare (west)', -28, -56), ('Place de la Gare (east footbridge)', 63, -17),
     ('Rue de la Côte (north ramp)', -83, -11), ('Rue de la Côte (east footbridge)', 46, 58, 0.85)],
    wt(823217733, 823217735, oneway=None), wt(823217734, 823217736, train='yes', uic='8530791'), wl(1, 31727646), wl('0.85;1', 1169604186),
    wl('-1;0.5', 32078637), wl('0.5', 1169604185, incline=None), wt(31728116, name='West underpass'),
    wt(32113180, name='Avenue de la Gare (Nord)'), wl('-0.5', 1410041533, local_ref='A;E', uic='8571849'),
    wl(-1, 1413423710, local_ref='D', uic='8571849'), wl('-0.5', 1410041537, bus='yes', local_ref='C', uic='8579625'), dr(28157543,
        31731063, 235894576, 139185050, 1169604184, 1314736904, 1314736909, 1178747456, 1505077697, 1169604173, 1169604183, 1169604171,
        1410041535, 1410041536, 35920581, 35920582, 1169604166, 45277796, 49157389, 44967943, 31727574, 1067589649, 33286141, 1169604164,
        1169604174, 1169604176, 1169604168, 90924579, 27179607, 1455328103, 1455328104),
    tn(-1, [300249663, 360423963, 309276967, 13770792063, 13770792064], layer=-1),
    ft(0, [10875619692, 1209598356], name='Place de la Gare'),
    wy([354976410, 1525372309], highway='steps', incline='down', level='1;0', step_count='38', wheelchair='no'), ft(None,
        [360416331, 10875636657, 10875636656, 10875636655, 10875636654], [10875636609, 416496448, 10875636660, 10875636612, 10875636613],
        name='Rue de la Côte'), fu('0.5;0.85', [10875636654, 10875636653, 6006853489], name='Rue de la Côte'),
    ft(None, [10951421931, 13770707124], [10875636652, 10875636590, 10875636613]), ft(None,
        [13770707121, 13770707130, 13770707122, 13770707123, 13770707124, 13770707125, 13770707126, 13770707127, 13770707128],
        name='Avenue de la Gare'), ft('-0.5', [13770707123, 12956403438], [416496448, 12956403445]), ft(-1, [13770707127, 12989134794]),
    ft(None, [416471652, 12956403444, 12956403443], name='Avenue de la Gare (Nord)'),
    extent_cut=[[-195, 0, -90, 110], [-90, 38, -10, 110], [-10, 62, 70, 110], [70, 82, 200, 110], [-90, -120, 200, -86],
        [138, -86, 200, -5]],
    area_names=[(-14, -19, -1, 'Underpass'), (52, 25, 1, 'East footbridge')],
    spots=[(-174.1, -57.8, -3.5), (-160.5, -51.0, -3.0), (-153.8, -46.4, -2.7), (-144.1, -53.7, -2.8), (-123.4, -36.6, -2.1),
        (-113.3, -27.9, -1.5), (-105.1, -27.5, -1.1), (-49.8, 9.2, 1.2), (-73.3, -70.4, -1.5), (-126.3, -91.4, -3.3),
        (-149.2, -99.1, -4.2)])
S('niederbipp', 'Niederbipp', (7.69498, 47.27041), (47.265, 7.687, 47.276, 7.703), (-72, -76, 68, 76),
    ['8500211', '8576964'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofstrasse')},
    [('Bahnhofstrasse / Station building (NW)', -16.2, 14.4), ('Bus Niederbipp, Bahnhof (west)', -43.1, -29.0),
     ('Bahnhofstrasse North', -16.2, 34.0), ('Schlüsselmattweg (SE underpass)', 19.6, -9.8, -0.49)],
    mvs((6006706653, -5.8, 7.48)), nds(('bus-n', -43.1, -24.5), ('bus-s', -43.1, -33.0)),
    rt(10345820, level=0, ref='3;4', train='yes', uic='8500211', wheelchair=None),
    rt(15536726, level=0, ref='11;12', train='yes', uic='8500211', wheelchair='yes'), wlw(-1, 159814112, indoor='yes', tunnel='yes'),
    wlw(-1, 1001383200, 1001383201, incline=None, indoor='yes', tunnel='yes'), wd('0;-1', 637086402, 637086400, 637086401),
    wu('-1;-0.49', 637086404), wlw(0, 159380358, highway='footway', name='Bahnhofstrasse'),
    w0(165886172, 928863847, 928863848, 928863849, 1537106267, 44383271), dr(159814113, 637086403, 263265782, 263265783, 507932679,
        507932680, 507932681, 507932682, 44383266, 44383272, 263266322, 382759264, 376887908, 29074548, 29104103, 29104105, 376258997,
        376259006, 376259043, 477308962, 477308963, 522658273, 554446460, 618974631, 618974632, 736704685, 997240685, 1029422731,
        1456104729, 1456104759, 1456104760, 1456104761, 1459829932, 1459829933, 1459832469, 1537106263, 1537106264, 1537106265, 1537110316,
        1554886053),
    wy(['bus-n', 292634418, 'bus-s'], bus='yes', highway='platform', level=0, name='Niederbipp, Bahnhof', pt='platform', uic='8576964'),
    ft(0, [2688829761, 'bus-n'], [292634418, 2688829756], name='Bahnhofstrasse'),
    extent_cut=[[-72, 22, -26, 76], [22, -76, 68, -28]], area_names=[(4.0, 0.0, -1, 'Underpass')])
S('niederglatt', 'Niederglatt ZH', (8.50347, 47.48707), (47.4835, 8.498, 47.491, 8.509), (-78, -158, 92, 208),
    ['8503313', '8510952'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bahnhofstrasse (bus stop)', -14.6, 81.2), ('Bahnhofstrasse (station forecourt)', -35.6, 61.3),
     ('Bahnhofstrasse (north underpass)', 15.1, 199.1, -0.39), ('Südstrasse (east underpass)', 66.3, 94.2, -0.26)],
    nds(('bus_bay', -14.6, 81.2), ('ramp_join', -12.4, 86.3)), wl(-1, 11842943, 31899603), wd('-1;0', 639324684),
    wu('-1;0', 639324685, 639324682, 639324681, 639324686), wl('-0.26', 11698653, 1232462972), dr(639324680, 31899601, 31899602, 10657159,
        672440232, 1454443474, 1556266086, 1556266087, 1556266088, 961042033, 961042034, 961042032, 961042036),
    fw([1170455903, 6024428238, 'bus_bay', 'ramp_join'], ['ramp_join', 6024428241]),
    ft(None, ['ramp_join', 373774969, 1784107261, 373774974, 13338541044, 373774977], [357278892, 1170455393]),
    fd('-1;-0.39', [1170455393, 357278885]), fu('-1;-0.26', [357278890, 6473275890]), ft('-0.26', [6473275890, 104681040]),
    spots=[(-7.4, 129.7, -1.1), (15.1, 199.1, -1.6), (23.2, 197.1, -1.6)], ground=[[-35.6, 61.3, 0]])
S('niederhasli', 'Niederhasli', (8.48951, 47.47811), (47.4747, 8.4843, 47.4816, 8.4945), (-195, -80, 165, 85),
    ['8503314', '8590723'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Niederhasli, Bahnhof)', -72.5, 39.5), ('Seebruggstrasse (south underpass)', 68.0, -26.9, -0.06),
     ('Farnweg (east)', 33.3, 12.8), ('Seestrasse (west footbridge)', -175.3, 43.2, -1.13)],
    wt(117969703, ref='1'), nt(984028481, uic='8503314'), wl(-1, 27339253, highway='path'), wd('-1;-0.29', 27339254, highway='path'),
    wd('-1;0', 117969692), wu('-1;0', 117969696), wt(653526209, 27373266, 1434441268, highway='unclassified'), wd('-1.29;-0.98', 833440310),
    wl('-1.26', 833440314), wl(0, 671866636, layer=None), wd('-1.26;0', 551229905), wu('-0.83;-0.69', 833440322),
    wu('-0.69;-0.55', 833440317), wu('-0.55;-0.38', 833440315), wu('-0.38;-0.26', 833440323), wu('-0.26;0', 833440308), dr(27339255),
    wy([300118729, 300118730], highway='path', incline='up', level='-1;0'), wy([300118730, 434321722], highway='path', level=0),
    ft(None, [104683718, 6473278520, 6473278519, 104683844]),
    level_height=4.0,
    spots=[(68.0, -26.9, -1.2), (13.4, -21.0, -0.6), (-70.0, 40.0, -0.7), (-84.6, 49.1, -0.8), (-126.2, 55.9, -2.0), (-157.3, 63.5, -3.5),
        (-159.3, 40.0, -4.1), (-156.0, 25.3, -5.4), (-156.0, 15.0, -5.2), (-172.0, 27.5, -5.4), (-175.3, 43.2, -5.3), (-175.9, 46.4, -5.1),
        (-179.1, 61.6, -4.5)])
S('niederweningen-dorf', 'Niederweningen Dorf', (8.38175, 47.5057), (47.5022, 8.37675, 47.5092, 8.38675), (-168, -68, 162, 102),
    ['8503318'], {-1: (-3.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Alte Stationsstrasse (north)', -108.3, 55.5), ('Alte Dorfstrasse (south underpass)', -153.3, 35.7),
     ('Alte Stationsstrasse (west underpass)', -149.5, 80.5), ('Surbsteig (east)', 150.2, -51.8)],
    wt(118040024, 1190185359, ref='1'), wl(-1, 449131149), wd('0;-1', 23218924, step_count=None), wu('-1;0', 449131150, step_count=None),
    dr(1055429037, 239360464, 406842238, 1047212521, 1050091424, 406842239, 167015011, 673839554, 695937479, 673837401, 32210272,
        1084618891, 1084618892, 1084618893))
S('nyon', 'Nyon', (6.23554, 46.3846), (46.3795, 6.2285, 46.39, 6.243), (-130, -205, 165, 155),
    ['8501030', '8570000'], {-1: (-6.2, 'NStCM platforms (21–22)'), 0: (0.0, 'Street level & underpass'), 1: (4.6, 'SBB platforms (1–3)')},
    [('Place de la Gare (south underpass)', 4, -65), ('Route de Saint-Cergue (NStCM / NW forecourt)', -35, -24),
     ('Avenue Viollier (station building)', 45, -30, 1), ('Avenue Viollier (Bus B/C south)', -12, -108),
     ('Cour aux Marchandises (Bus A / NE)', 95, 24, 1)],
    nds(('splaza-wall', -3.1, -66.8), ('splaza-e0', -0.5, -83.5), ('splaza-e1', 3.0, -78.0), ('splaza-e2', 11.5, -66.0),
        ('bus-c-mid', -8.0, -120.7)), wl(1, 210675017, uic='8501030'), rt(7629210, level=1, uic='8501030'),
    wl(-1, 530082806, uic='8501030'), wl(-1, 530082805), wu('-1;0', 50258714),
    wl(0, 530220698, area='yes', highway='pedestrian', indoor='yes', tunnel='yes'), w0(1059173377, 1245201678),
    wl(0, 530220693, 1093107186, 1093107187, 1059173378, 796383533, 1101805660, 1273584963, 1273585122, 903602871, 903602870),
    wuw('0;1', 530220696), wu('0;1', 530220697, step_count=None), wl(1, 642529604, 642529606), wu('0;1', 530220690),
    wu('0;0.41', 1093107105), wl('0.41', 1230928614), wuw('0;0.41', 688352026), wuw('0.41;1', 688432222),
    wlw(1, 1323414654, 1323414651, 1323414653, 1323414652, 1323414650, 1452297571, 1452297572, 688352024),
    wl(1, 903602873, bus='yes', uic='8570000'), wdw('0;1', 133789337), wd('0;0.29', 684066810), wd('0;0.52', 1273584967), dr(530220692,
        530220691, 903602870, 530082800, 483938561, 1101805657, 1173603817, 1101805658, 1273584958, 1273584960, 1273584961, 677030777),
    tn(-1, [11925671207, [-24.5, -13.5], 5148276779], indoor='yes'),
    wy([5149171891, 'splaza-wall', 1837005761, 1390256918, 'splaza-e0', 'splaza-e1', 'splaza-e2', 5149171868, 5149171892, 11575999465,
         5149171891],
        area='yes', highway='pedestrian', level=0), ft(1, [5149171869, 5149171867]), fd('0.69;1', [5149171867, 6455596312]),
    wy([8392315532, 'bus-c-mid', 8392315531], bus='yes', highway='platform', level=0, local_ref='C', name='Nyon Gare', pt='platform',
        shelter='yes', uic='8570000'), fw(['bus-c-mid', 14364913271]),
    level_height=4.6, extent_cut=[[-96, -205, 10, -162], [65, -205, 165, -55], [-130, 50, 20, 155], [-130, -120, -68, -25]],
    area_names=[(-12, -49, 0, 'Main underpass'), (-3, -78, 0, 'Place de la Gare'), (-33, -24, 0, 'Route de Saint-Cergue')])
S('oberglatt', 'Oberglatt ZH', (8.51039, 47.47022), (47.4673, 8.5061, 47.4731, 8.5146), (-110, -160, 120, 160),
    ['8503312', '8573237'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (east side)', 22.6, 17.7), ('Kaiserstuhlstrasse (underpass)', 57.2, 69.8, -0.47),
     ('Allmendstrasse (underpass)', 63.3, 2.0, -0.21), ('West side (underpass)', -28.7, 17.3, 0.57)],
    wl(-1, 680201206, 11286912, 639322285, 1282401738, 1282401739), dr(1274739109, 639322284),
    fu('-1;0', [6024408786, 11836107331, 6024408787]),
    level_height=4.0, area_names=[(20, 18, -1, 'Underpass')],
    spots=[(-23.7, 14.8, 1.5), (63.3, 2.0, -1.3), (57.2, 69.8, -2.1), (50.1, 46.7, -1.4), (-28.7, 17.3, 2.2)],
    ground=[[22.6, 17.7, 0], [50.2, 34.1, -1], [48.4, 39.8, -1]])
S('oberwinterthur', 'Oberwinterthur', (8.759833, 47.506943), (47.5047, 8.7557, 47.5111, 8.7651), (-135, -135, 80, 160),
    ['8506016', '8587017'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Forecourt and bus stop A (ramp to the underpass)', 18.5, 83.7), ('South underpass (west)', -54.2, -30.1),
     ('South underpass (east)', -7.9, -101.4, -0.81)],
    wl(-1, 114720319, 37373731, 75330134, 4249801, 732435478), wl('-1;0', 114720300, 114720293, 1162742639, 903733997),
    wl('-1;-0.49', 702056300), wl('-0.49', 702056301, 114720303, 966975428, incline=None), wl('-0.49;-0.3', 702056299),
    wl('-0.49;-0.28', 1135136644), wt(903733998, highway='path'), wl('-1;-0.81', 37373730), wl('-1;-0.28', 732435477),
    dr(114720295, 966975427, 114720322, 966124657, 966124659, 966124658, 903733999, 757879783, 75330122, 75330181, 75330147),
    ft(-1, [6592982599, 1298772415], covered='yes'),
    ft('-1;0', [1298772415, 1298772348, 6592982601, 1298772393, 1298772395], covered='yes'),
    level_height=4.0, extent_cut=[[-135, 100, 0, 160], [-135, 45, -70, 100], [40, -135, 80, -110], [-135, -135, -12, -98.5]],
    spots=[(24.5, 94.0, -1.3), (-22.7, -81.8, -1.1), (30.0, -74.0, -1.6), (61.6, -56.1, -0.9), (-3.8, -94.1, -3.0), (13.2, -62.7, -1.5),
        (54.9, -24.2, -0.8), (75.3, -11.8, -0.6)],
    skip_edges=[['8506016', -24, -27, "edge 2: no kerb of a track 2 in SBB's data (3 and 4 only), no sector sign, and OSM has no path onto its platform"]])
S('oensingen', 'Oensingen', (7.70983, 47.28505), (47.2795, 7.7015, 47.2905, 7.7185), (-102, -162, 230, 122),
    ['8500212', '8572372', '8590435'], {-1: (-3.7, 'Underpass'), 0: (0.0, 'Platforms & Bahnhof')},
    [('Bahnhof / Station building (north)', 9.9, 31.8), ('Bus Oensingen, Bahnhof (Bahnhofplatz)', 26.4, 48.7),
     ('Bahnhof West (ASm Platform 7/8)', -26.3, 18.0), ('Grabenackerstrasse / Bus Bahnhof Süd', 61.2, -22.1, -0.59)],
    mvs((250601628, 26.4, 16.13), (2007151630, 44.7, -4.4)), nds(('p1-conc', 18.0, 16.5), ('p1-join', 21.0, 11.5), ('bus-s-1', 62.5, -11.5),
        ('bus-s-mid', 62.5, -7.4), ('bus-s-2', 62.5, -3.5), ('bus-n-1', 23.0, 38.0), ('bus-n-mid', 26.8, 41.8), ('bus-n-2', 30.4, 44.1)),
    wlw(0, 190994369, ref='1', train='yes', uic='8500212'), rt(10225419, level=0, ref='3;4', train='yes', uic='8500212', wheelchair='yes'),
    wlw(0, 190994365, ref='5', train='yes', uic='8500212'), rt(13428234, level=0, ref='7;8', train='yes', uic='8500212', wheelchair='yes'),
    wlw(-1, 190107911, indoor='yes', tunnel='yes'), wlw(-1, 1001368730, incline=None, indoor='yes', tunnel='yes'), wu('-1;0', 190107910),
    wuw('-1;0', 308282971, highway='footway'), wd('0;-1', 308282969), wuw('-1;-0.68', 1001368729, indoor='yes', tunnel='yes'),
    wuw('-0.68;0', 308282968), wlw('-0.59', 636878553, 676247369),
    wlw(0, 308282970, 929577469, 775225580, 791529222, 121997719, 191001950, 460366778, 308254502, 308254503, oneway=None), dr(23176505,
        636878552, 263115820, 776227213, 297159397, 297169194, 929577466, 929577467, 27199302, 48894376, 48894383, 48894405, 569989287,
        263258521, 308282967, 263107717, 27199351, 27199275, 27199337, 27199369, 124907212, 793558224, 812901181, 27199196, 27199278,
        27199086, 27199227, 27199217, 27199174, 191001952, 952312463, 964061924, 1099927499, 1349618542), ft(0,
        [3135783747, 'p1-conc', 'p1-join'], [298472797, [2.0, 19.5], 10695543368, [12.5, 16.5], 'p1-conc'], [7232600938, 10695543368],
        covered='yes'), fu('-1;-0.59', [2007151630, 2687331692, 3135783743, 250601636, 6005086258]), ft('-0.59', [6005086258, 2007151629]),
    stp('-1;-0.59', [2007151630, 6005086256]), wy(['bus-s-1', 'bus-s-mid', 'bus-s-2'], bus='yes', highway='platform', level='-0.59',
        name='Oensingen, Bahnhof Süd', pt='platform', uic='8590435'),
    ft('-0.59', [6005086258, [61.2, -13.8], 'bus-s-1'], ['bus-s-1', 2687375012], name='Grabenackerstrasse'),
    wy(['bus-n-1', 'bus-n-mid', 'bus-n-2'], bus='yes', highway='platform', level=0, name='Oensingen, Bahnhof', pt='platform',
        uic='8572372'), ft(0, [582753036, 'bus-n-1'], ['bus-n-2', 7232600940], name='Bahnhof'),
    extent_cut=[[-102, 55, -40, 122], [-40, 88, 45, 122], [105, -162, 230, -20], [30, -162, 105, -90]],
    area_names=[(35.0, 6.0, -1, 'Underpass')],
    skip_edges=[['8500212', -30.7, -30.6, 'duplicate ATLAS ref 5 edge 63 m SW over yard sidings 45/46 with no platform; OeBB platform 5 (W190994365, stop_position N250601623) sits at (4.7, 52.3)']])
S('oerlikon', 'Zürich Oerlikon', (8.5445, 47.4118), (47.4085, 8.5385, 47.4155, 8.5505), (-230, -150, 210, 175),
    ['8503006', '8580449', '8591062'], {-1: (-5.3, 'Underpasses'), 0: (0.0, 'Street level')},
    [('Station building (south side)', -20, -50), ('Max-Frisch-Platz (north side)', -101, 43),
     ('Schaffhauserstrasse (east passage)', 134, 80, -1), ('Wattstrasse (east passage)', 78, 117, -1)],
    dr(993021041, 1244283053, 102831827, 102831829, 454724162), wy([9174159581, 5708814619], foot='designated', highway='path', level=-1),
    ft(-1, [4512555711, 7484880581]), ft(None, [1187483633, 6483754066]),
    wy([1187483550, 1187483633], highway='steps', incline='up', step_count='9'),
    wy([1187483633, 6483754074, 4512555694], highway='steps', incline='up', step_count='18'),
    level_height=4.0, layers=LAYERS_3, extent_cut=[[90, 150, 210, 175]],
    area_names=[(-88, -6, -1, 'West underpass'), (-109, 1, -1, 'West underpass'), (70, 60, -1, 'East underpass')],
    spots=[(117, 36, -4.6), (95, 29, -3.0), (150, 84, -6.7), (117, 133, -5.1), (113, 141, -5.4), (140, 120, -6.6), (180, 60, -6.3),
        (171, 36, -6.0), (150, 16, -5.3), (130, 0, -4.7), (130, -60, -1.6), (160, -100, -2.0), (100, -60, 0.8), (113, -128, 1.1),
        (87, -12, 0.4), (89, -20, 0.4), (85, 0, -0.1), (77, 9, -1.0), (61, 140, -0.6), (65, 116, -0.2), (62, 154, -0.9)])
S('olten', 'Olten', (7.9078, 47.3522), (47.3485, 7.901, 47.356, 7.9145), (-170, -240, 140, 280),
    ['8500218', '8572352'], {-1: (-4.2, 'Underpasses'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (bus station)', -75, 20), ('Tannwaldstrasse (east side)', 68, 23),
     ('Tannwaldstrasse (south underpass, lift)', 47, -78)],
    dr(1545533467), fw([4351597415, 7238642096, 3854087345, 3854077180, 7238642097, 3854076454, 7238642098, 7238642099]),
    level_height=4.0, layers=LAYERS_3, credits=None, area_names=[(0, 27, -1, 'North underpass'), (0, -70, -1, 'South underpass')])
S('opfikon', 'Opfikon', (8.5616, 47.4298), (47.4265, 8.5566, 47.4333, 8.5668), (-85, -150, 80, 195),
    ['8503340', '8590742'], {-1: (-6.7, 'Platform'), 0: (0.0, 'Street level')},
    [('Giebeleichstrasse (south lift, bus stops)', -1.6, -40.6), ('Giebeleichstrasse (south stairs)', 7.7, -11.6),
     ('Schaffhauserstrasse (north stairs)', 36.7, 130.2), ('Schaffhauserstrasse (north lift)', 42.1, 170.0)],
    wt(108032638, ref='1;2'),
    level_height=4.0,
    stop_names=[[17.8, -43.4, 'Opfikon, Bahnhof (Giebeleichstrasse, towards south-east)', 'bus'],
        [-17.7, -17.4, 'Opfikon, Bahnhof (Giebeleichstrasse, towards north-west)', 'bus'],
        [39.9, 156.4, 'Opfikon, Bahnhof (Schaffhauserstrasse, north-west side)', 'bus'],
        [50.2, 149.8, 'Opfikon, Bahnhof (Schaffhauserstrasse, south-east side)', 'bus']])
S('ostermundigen', 'Ostermundigen', (7.48172, 46.95671), (46.952, 7.475, 46.9615, 7.4885), (-86, -154, 114, 142),
    ['8507002', '8577003'], {-2: (-4.7, 'Street level & Bus'), -1: (-3.6, 'Station underpass'), 0: (0.0, 'Platforms')},
    [('Bahnhofplatz / Station building (west)', -20, -13), ('Bernstrasse West (Bus B)', -55, -128, -2),
     ('Bernstrasse / Poststrasse (Bus A & D)', 85, -55, -2), ('Breiteweg (west stairs)', -55, 1, -2),
     ('Poststrasse (provisional ramp to 2/3)', 32, 39, -2)],
    mvs((2165751400, -8.1, -11.7), (5491809032, -14.4, -12.9)),
    nds(('bus-a', 96.5, -50.5), ('bus-d', 77.5, -33.5), ('bus-bhf', 88.5, -90.0)), wlw(0, 316307961, uic='8507002'),
    rt(8131691, level=0, uic='8507002', wheelchair='yes'), wl(-1, 206560563, 766719150), wu('-1;0', 206560559, 206560560, 206560564),
    wu('-2;0', 189804010), wlw(-2, 766715362, 1454092028, 1454092027, 1454094074, 558881540, 558881536, 766728368, 1364260116, 1364260117,
        1424725543, 1424725544, 1424725545, 1424725546, 1424725547, 1424725548), w0(766715361, 213836167, 1476191544),
    wlw(0, 189804011, highway='footway'), wt({'demolished:highway': None, 'level': '-2', 'wheelchair': 'yes'}, 1449484005),
    wlw(-2, 908163847, uic='8577003'), dr(213836166, 1441681743, 1464598419, 1441632255, 1363030806, 715285506, 715285505, 715285504,
        715285503, 1454188577, 1454188578, 25596689, 766721050, 363584696, 571424939, 715287890, 715287891, 715287892, 1494759608,
        571615965, 1441682028, 1465326176, 1465326177, 1465326178, 571417990, 571417994, 44632780, 1363030152, 1363030151, 37044383,
        1364260110, 1364260118, 327412881), fu('-2;0', [4839052696, 3224169715, 286549660, 3224169721, 3224169730, 7160690713, 286549661]),
    fw([286549661, 3224169714, 7160690714, 7160690712, 2234647635]), fu('-2;0',
        [13434520685, 13434520686, 13434520687, 13434520688, 13434520689, 13434520690, 13434520691],
        name='Provisorischer Zugang Mittelperron'), ft(0, [13434520691, 13434539648], name='Provisorischer Zugang Mittelperron'),
    ft(-2, [6310810888, 5390695975], [4266835452, 5390695985], name='Bernstrasse'), ft(-2, [13095741648, 13095741643],
        [12620065174, 13095741645, 12620065175, 12620065176, 12620065177], [12620065174, 'bus-a'], [12620065177, 'bus-d'],
        [12633288002, 'bus-bhf']), ft(-2, [13434520685, 13439794396, 13227732226, 13692344844, 13335496954], foot='designated'),
    wy([[93.5, -52.5], 'bus-a', [99.5, -48.5]], bus='yes', highway='platform', level=-2, local_ref='A', name='Ostermundigen, Bahnhof',
        pt='platform', ref='A', uic='8577003'), wy([[76.5, -29.0], 'bus-d', [78.5, -38.0]], bus='yes', highway='platform', level=-2,
        local_ref='D', name='Ostermundigen, Bahnhof', pt='platform', ref='D', uic='8577003'), wy([[85.0, -88.0], 'bus-bhf', [92.0, -92.0]],
        bus='yes', highway='platform', level=-2, name='Ostermundigen, Bahnhof', pt='platform', uic='8577003'),
    modes_from_osm=True, extent_cut=[[-86, 18, -40, 142], [38, 66, 114, 142], [-36, -154, 114, -108], [-86, -86, -60, 18]],
    area_names=[(-2, -11, -1, 'Station underpass')])
S('otelfingen', 'Otelfingen', (8.38854, 47.45508), (47.4515, 8.383, 47.459, 8.3945), (-125, -62, 128, 78),
    ['8503528', '8576235'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus stop (Otelfingen, Bahnhof)', -15.8, 11.8), ('Bahnhofstrasse (north ramp)', -11.0, 29.6, -0.19),
     ('Neue Riedstrasse (south)', 30.2, -20.6, -0.33), ('Riedstrasse (east)', 101.6, 55.4)],
    nds(('bus_bay', -15.8, 11.8)), wl(-1, 91650284), wd('-1;0', 637074928), wu('-1;0', 91650291), wu('-0.88;0', 91650285),
    wl('-0.33', 91650287, 113742986, 91650288), wu('-0.33;0', 637074927), wd('-0.19;0', 1235297236), wd('-0.33;-0.19', 1235297235),
    wl('-0.14', 1074459931), wu('-0.14;0', 637074926), wt(91650293, highway='footway'), wl(0, 96332856, highway='unclassified'),
    dr(91650295, 91650290, 91650286, 113728757, 26460420, 67026992, 67027174, 91650289, 96332855, 160644118, 160644121, 160644123,
        160644125, 468697825, 468697827, 468697828, 468697834, 38617541, 38617553),
    ft(None, [1064853768, 5617313052], [1064853793, 1064853780, 1064853768]),
    fd('-0.88;-0.19', [5617313052, 1064853762, 1064853784, 1064853759, 1064853800]), fd('-1;-0.88', [1064853800, 6006620640]),
    ft(-1, [6006620640, 1064853798], [1064853765, 1064853786]), fu('-1;-0.67', [1064853786, 1064853763]),
    fu('-0.67;-0.33', [1064853763, 14049724573, 1064853760], [11466857071, 1064853785, 11466857072, 1064853789]),
    ft('-0.67', [1064853763, 11466857071]), fu('-0.33;0', [1064853789, 1064853795, 11466857073, 11466857074, 1064853770]),
    fw([1064853770, 1064853792], [1064853771, 'bus_bay', 1064853793], [1064853771, 7074720029]),
    spots=[(-11.0, 29.6, -1.2), (0.3, 26.8, -1.2), (-61.2, 7.2, -0.8)], ground=[[28.5, 48.3, 0]])
S('otelfingen-golfpark', 'Otelfingen Golfpark', (8.40158, 47.45584), (47.4513, 8.3951, 47.4603, 8.4081), (-112, -36, 222, 38),
    ['8503525'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Platform')},
    [('Golfpark parking (north)', 47.7, 29.6, -0.58), ('Golfpark (south underpass)', 42.0, -30.0, -1)],
    nds(('golfpark_s', 42.0, -30.0)), wd('-0.12;0', 1446855396, 1446855394), wl('-0.12', 1446855395), wu('-0.40;-0.23', 96332836),
    wu('-0.58;-0.40', 96332853), wd('-0.63;-0.58', 96332862, layer=None), wd('-1;-0.63', 383749621), dr(96332854, 96332838),
    fu('-0.23;-0.12', [1116490914, 1116491075, 13275217996]), ft('-0.12', [13275217996, 13275217995]),
    ft('-0.58', [9308315228, 9308315222, 9308315229]), ft(-1, [1116490961, 'golfpark_s']),
    extent_cut=[[-112, 22, 24, 38], [72, 6, 222, 38]], spots=[], ground=[[43.0, 30.0, -0.58], [44.0, -18.0, -1]])
S('palezieux', 'Palézieux', (6.83761, 46.54229), (46.537, 6.8295, 46.5475, 6.8455), (-62, -145, 138, 205),
    ['8504014', '8570440'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platforms & Rue de la Gare')},
    [('Bâtiment de la gare (main entrance)', 15.8, 30.8), ('Rue de la Gare (Bus Palézieux, gare)', 22.4, 28.3),
     ('Gare TPF / Place des Bus (south)', 4.3, -1.3), ('Rue de la Gare Nord (Platform 1 NE)', 39.2, 85.5)],
    nds(('p1-ramp-portal', 4.8, 26.22), ('p23-portal', 2.15, 55.15), ('p23-mid', -2.0, 47.0), ('p23-ne', 14.3, 78.6),
        ('bus-rue-gare', 20.5, 16.6)), wlw(0, 230505089, uic='8504014'), rt(10380885, level=0, uic='8504014', wheelchair='yes'),
    wlw(0, 277017343, ref='11;12', uic='8504014'), wlw(0, 753051952, 1529558858, uic='8570440'), wlw('-0.34', 1027698776, layer=None),
    wuw('-0.34;0', 639318806, layer=None), wu('-0.34;0', 639318809), wlw(-1, 1529567970), wu('-1;0', 639318808, 639318810, layer=None),
    wlw(-1, 1027698777, incline=None, tunnel='yes'), w0(753382443, 1027698774, 1027698775, 1027698778, 727419318, 1194972985, 1027698781,
        1227112815, 1529558859, 639318812, 1351817121, 1362031956, 1362031957), wl(0, 639318813, incline=None),
    dr(753382442, 639318807, 1351817106, 1351817108), tn(-1, [13941836510, 6024381569], layer=-1),
    tn('-1;-0.67', [6024381569, 'p1-ramp-portal'], incline='up', layer=-1), fu('-0.67;-0.34', ['p1-ramp-portal', 6024381570]),
    tn('-1;-0.85', [6024381568, 'p23-portal'], incline='up', layer=-1), fu('-0.85;0', ['p23-portal', 6024381573]),
    fw([6024381574, [-9.7, 35.7], [-7.1, 41.4], 'p23-mid', [-0.1, 56.2], [10.5, 76.5], 'p23-ne', 6024381573],
        [6024381574, [-5.0, 34.0], [-2.3, 40.3], 'p23-mid', [4.7, 54.4], [15.6, 75.1], 'p23-ne']),
    ft(0, [12506981924, 410724661, 'bus-rue-gare', 6343196016, 6343196015], name='Rue de la Gare'),
    extent_cut=[[72, -145, 138, 55], [-62, 115, 25, 205]], area_names=[(3, 41, -1, 'Underpass')],
    stop_names=[[4.0, -13.7, 'Palézieux, gare (east bay)', 'bus'], [21.4, 16.6, 'Palézieux, gare (Rue de la Gare)', 'bus'],
        [-7.5, -24.0, 'Palézieux, gare (west bay)', 'bus']])
S('payerne', 'Payerne', (6.94045, 46.81979), (46.815, 6.9325, 46.8245, 6.9485), (-115, -115, 90, 96),
    ['8504134', '8504780'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Platforms & Rue de la Gare')},
    [('Bâtiment de la gare (main entrance)', -50.9, -8.2), ('Place de la Gare (Bus Payerne, gare)', -33.9, 16.6),
     ('Rue de la Gare Sud-Ouest (underpass NW)', -76.6, -25.9), ('Rue du Favez (underpass SE)', -22.7, -92.3)],
    nds(('p23-portal', -36.85, -36.99), ('p45-portal', -25.44, -47.31), ('p23-mid', -41.8, -42.5), ('p23-ne', -19.5, -16.3),
        ('p45-sw', -28.0, -49.6), ('p45-ne', -7.5, -26.7), ('bus-e', -10.5, 31.0)), wlw(0, 186816630, uic='8504134'),
    rt(13424311, 13424310, level=0, uic='8504134', wheelchair='yes'), w0(997724256, 1004135906, 997724223, 1004135907, 639318362, 997724226,
        1333488713, 1086774021, 642515464, 1086763109, 129319920, 1021493690, 642515459, 997724218, 1222823368, 1239458622, 997724228,
        997724231), wuw('-0.85;-0.51', 997724216), wlw('-0.51', 1004135905, 1004135908, 639318363), wu('-0.51;0', 997724212),
    wd('0;-0.51', 997724213), wlw(0, 997724214, incline=None), wdw('0;-0.51', 997724215), wu('-1;0', 639318361, 639318360, 639318357),
    wlw(-1, 639318356), wuw('-1;0', 1001015842), dr(639318355, 639318359, 639318358, 1155617800, 966260820),
    tn(-1, [9239866710, 6024379239, 6024379240, 6024379241, 6024379242], layer=-1),
    tn('-1;-0.85', [9239866710, 1516440212], incline='up', layer=-1), tn('-1;-0.65', [6024379240, 'p23-portal'], incline='up', layer=-1),
    fu('-0.65;0', ['p23-portal', 6024379249]), tn('-1;-0.67', [6024379241, 'p45-portal'], incline='up', layer=-1),
    fu('-0.67;0', ['p45-portal', 6024379248]),
    fw([6024379250, [-58.4, -56.4], [-49.2, -45.7], 'p23-mid', [-39.6, -34.7], [-24.2, -16.4], 'p23-ne', 6024379249],
        [6024379250, [-53.9, -60.9], [-44.5, -50.3], 'p23-mid', [-34.1, -39.2], [-18.9, -20.9], 'p23-ne'],
        ['p45-sw', [-27.8, -45.2], [-11.6, -26.8], 'p45-ne', 6024379248], ['p45-sw', [-23.2, -49.2], [-7.0, -30.7], 'p45-ne']),
    ft(0, [9212364474, 'bus-e', 9212364475], ['bus-e', 6048543331], name='Place de la Gare'),
    ft(0, [9212364499, 9239866708, 9212364520], [9212364520, 9212364639, 6024379252], name='Rue de la Gare'),
    extent_cut=[[-115, 45, -45, 96], [35, -115, 90, -45]], area_names=[(-45, -46, -1, 'Underpass')])
S('pfaeffikon', 'Pfäffikon ZH', (8.78539, 47.36677), (47.3639, 8.7812, 47.3697, 8.7896), (-125, -110, 100, 120),
    ['8503301', '8573499'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Zelglistrasse)', 17.4, -5.7), ('Station building (Bahnhofstrasse)', -29.6, -0.8),
     ('Bahnhofstrasse (underpass)', -82.1, 46.3), ('Zelglistrasse (underpass)', -75.3, 93.7)],
    wl(-1, 581786559), dr(32845721), tn(-1, [370015771, 5565823227], layer=-1), ft(None, [5565823227, 370015775], layer=-1, tunnel='yes'),
    ft(None, [2919830757, 8236772842, 8236772853, 8236772871, 2919830306, 2919830760, 5565823231, 2919830761],
        [5565823223, 1429451832, 3406951345, 1421479129, 3565578146], [6338020947, 6338020948]),
    level_height=4.0, area_names=[(-75, 75, -1, 'Underpass')],
    spots=[(-93.8, 58.2, -2.4, 'bridge'), (-103.4, 49.5, -0.8), (-81.7, 45.1, -0.5), (-85.4, 39.1, -0.7)], ground=[[-75.3, 93.7, 0]],
    links=[[17.4, -5.7, 14.5, -8.4, 0], [-10.0, 24.3, -12.8, 21.7, 0], [45.0, -35.8, 42.0, -38.6, 0]])
S('pfaeffikon-sz', 'Pfäffikon SZ', (8.77923, 47.20321), (47.1995, 8.772, 47.207, 8.7875), (-232, -60, 222, 44),
    ['8503209', '8573800'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofstrasse (station building & underpass)', -69, -35), ('Bus terminal (forecourt)', -51, -34),
     ('Bahnhofstrasse East (Bus G/H)', 48, -41), ('Kanalweg (north ramp)', -37, 24, -0.2), ('Kanalweg (north stairs)', -76, 27, -0.2)],
    nds(('bus-h', 70.0, -38.5)), rt(13347714, 13347728, pt=None, railway=None), wl(0, 97249158, area='yes', uic='8503209'),
    wlw(0, 97249187, area='yes', uic='8503209'), wl(0, 97249199, uic='8503209'), wt(1289317724, ref='5'), wl('-1;0', 639317230, 639317232),
    wlw('-1;0', 639317231, 639317233), wlw('-1;-0.20', 639317235), wuw('-0.20;0', 680685894),
    wl('-0.20', 639317236, 639317237, 25068604, 41685208), wl('-0.41', 995022111, incline=None), wl('-0.41;0', 995022110),
    wl(0, 296905664, incline=None), wlw(0, 1125290462, 995027722, 995027723, 995027724, 995027725, 995027726, 995027727, uic='8573800'),
    dr(995036846, 25098528, 639317234, 296905622, 296905623, 1136919709, 1136919710, 1136919711, 1136919712, 1136919713, 1136919714,
        1136919715, 1155282675), tn(-1, [6024369256, 6024369253, 6024369250, 3007146713], layer=-1),
    stp('-1;0', [3007146713, 1033535606], covered='yes'), stp('-1;-0.20', [6024369256, 6024369257], step_count='19'),
    stp('-0.20;0', [6024369257, 6024369258], step_count='6'), fu('-1;-0.41', [3007146713, 3007146714, 3007146715]),
    ft('-0.41', [3007146715, 3007146716]), fu('-0.41;0', [3007146716, 3007146717, 7464753808]),
    fw([7464753808, 9188328628, 1033535625], [9188369662, 10290411661]),
    ft(None, [9188369665, [59.0, -39.5], 'bus-h', 271382359], name='Bahnhofstrasse'),
    extent_cut=[[105, -60, 222, -28]], area_names=[(-68, 0, -1, 'Underpass')])
S('pratteln', 'Pratteln', (7.69125, 47.52282), (47.518, 7.682, 47.5275, 7.7005), (-162, -222, 172, 52),
    ['8500021', '8594994', '8578351', '8517414'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz / Güterstrasse (south)', 7, -35), ('Bahnhofstrasse (Bahnhof Süd)', 49, -39), ('Wasenstrasse (Bahnhof Nord)', -9, 26),
     ('Bahnhofstrasse (Tram 14)', 48, -175)],
    nds(('bus-h-n', 42.8, -160.0), ('bus-h-s', 42.3, -169.5)), wl(0, 102438361, uic='8500021'),
    rt(5652857, 5652856, level=0, uic='8500021'), wlw(0, 684414175, local_ref='A', ref='A', uic='8594994'),
    wlw(0, 379943933, local_ref='B', ref='B', uic='8594994'), wlw(0, 379943932, local_ref='C', ref='C', uic='8578351'),
    wlw(0, 684414179, local_ref='D', ref='D', uic='8578351'), wlw(0, 382861803, local_ref='E', ref='E', tram='yes', uic='8517414'),
    wlw(0, 382861802, local_ref='F', ref='F', tram='yes', uic='8517414'),
    wlw(0, 688953314, bus='yes', local_ref='G', ref='G', uic='8517414'), wdw('0;-1', 379500042, 379500046),
    wu('-1;0', 379500047, 379500048, 379510843, 379500041), wuw('-1;0', 637090470), wuw('-1;-0.5', 379500043), wu('-0.5;0', 639311820),
    dr(642513172, 639311819, 1063802294, 1063802293, 1063802292, 1063802295, 382861183, 382861186, 971182686), wy(['bus-h-n', 'bus-h-s'],
        bus='yes', highway='platform', level=0, local_ref='H', name='Bahnhofstrasse', pt='platform', ref='H', uic='8517414'), ft(0,
        [5251782067, 5251782063, 1619375708, 'bus-h-n', 'bus-h-s', 13685648162, 7105257317, 1619375649, 6462505871, 6462505872],
        name='Bahnhofstrasse'), fw([7105257320, 3860697331], [7105257317, 3860697320], [6412182400, 6412182402], [6456649467, 1964982893],
        [6412182407, 1619375785], [6412182407, 3860701833], [6024334940, 293611246]), ft('-0.5', [3828005467, 6024334939, 6024334937]),
    fu('-0.5;0', [6024334937, 6024334938]), ft(0, [6024334940, [31.7, -19.5]], covered='yes'),
    modes_from_osm=True, extent_cut=[[-162, -222, 10, -45], [110, -222, 172, -45], [30, 32, 172, 52], [-162, 42, -55, 52]],
    area_names=[(7, 0, -1, 'Underpass')])
S('raemismuehle-zell', 'Rämismühle-Zell', (8.81935, 47.44151), (47.43801, 8.81435, 47.44501, 8.82435), (-78, -64, 78, 68),
    ['8506006', '8580531'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz / Bus stop', -21.4, -14.0), ('Tösstalstrasse (north-east stairs)', 28.4, 21.2, -0.16),
     ('Tösstalstrasse (north-east ramp)', 9.2, 54.3, -0.47), ('Bahnhofplatz (north-west)', -49.2, 7.1, -0.12)],
    wl(-1, 34964293), wu('-1;0', 34964324), wd('-0.16;-1', 34964289), wd('-0.47;-1', 197046000), wl(0, 252158376),
    wt(923258902, name='Bahnhofplatz'), dr(34964286, 923258901, 34546550, 254710223, 254710221, 254710210, 283533181, 419356375, 283533215,
        40546368, 196767059, 254710206, 419356348, 419356347, 32973215, 34546570, 923258900, 252158380, 252158391, 252158371),
    fu('-0.47;-0.16', [2073351613, 2073351609, 410316547], name='Tösstalstrasse'),
    wy([400776778, 11447816387, 11447816383, 410317547], [410317547, 2582596483, 2582596423], highway='residential', name='Bahnhofplatz'),
    spots=[(-49.2, 7.1, -0.9), (-45.0, 5.3, -0.9), (-21.4, -14.0, -0.6), (0.7, -32.4, -0.6), (11.0, -40.7, -0.6)])
S('raeterschen', 'Räterschen', (8.794945, 47.498825), (47.49533, 8.78995, 47.50233, 8.79995), (-122, -62, 122, 62),
    ['8506015', '8595913'], {-1: (-3.1, 'Underpass'), 0: (0.0, 'Street level')},
    [('St. Gallerstrasse / Bus stop (north)', 12.1, -31.0), ('St. Gallerstrasse / Bus stop (south)', 10.9, -42.0),
     ('St. Gallerstrasse (east underpass ramp)', 63.4, -33.3), ('Stationsstrasse (north stairs)', 32.7, 2.0, -0.32),
     ('Im Heidenloch (north ramp)', 6.9, 10.2, -0.32)],
    wt(120595010, area='yes'), wl(-1, 51682527, 126109732, 685288580, 685288588), wd('0;-1', 51682526, 706624500),
    wl('-0.32', 685288582, name='Im Heidenloch'), wd('-0.32;-1', 685288584), wl('-0.32', 1478747741, 685288589, incline=None),
    wd('0;-0.32', 685288586), wl('-0.32', 685288583, name='Stationsstrasse'), wl(0, 126109740), wl('-0.32', 8505908),
    wu('-0.32;0', 639303895), wu('-0.16;0', 126109727), wl(0, 1279719900, 1279719886, 1279719884, 1279719890, step_count='2'),
    wl(0, 51682525, 706624501, name='St. Gallerstrasse'), dr(126109734, 25487876, 1478747742, 37960661, 1011435285, 918597734, 918219703,
        918219705, 25487888, 25487887, 25487889, 25487890, 25487891, 25487892, 25487893, 25487894, 685284606, 685284607, 685284608,
        685284609, 685284610, 685284611, 685284612, 753762572, 753762573, 328865364, 328865386, 37392039, 37376207, 37376208, 8505916,
        25487882, 8505907, 1011998376, 1011998375, 135869455, 1011435290, 135869456, 715189034), fu('-1;-0.32', [659775637, 6421628258]),
    fu('-0.32;0', [6421628258, 1398911405, 1398911404]), ft('-0.32', [6024280339, 6421628257, 277729493], name='Im Heidenloch'),
    wy([6421628259, 7042409274, 1351839120, 1398911399], highway='residential', incline='up', level='-0.32;-0.16', name='Stationsstrasse'),
    ft(0, [6640110987, 4879769064, 4879769062, 4879769057, 11879514684, 11879514685], name='Bahnhofplatz'), ft(0,
        [6640098175, 6640098176, 6640098177, 6640098178, 6640098182], [6640098175, 6640110987, 6694685356, 6694685357],
        [6640110986, 6640098184, 6640110988], [6640110991, 6640110990, 9331886796, 6640110985, 6640110986], name='St. Gallerstrasse'))
S('rafz', 'Rafz', (8.54277, 47.603165), (47.5998, 8.5375, 47.6068, 8.5485), (-130, -118, 132, 145),
    ['8503404', '8573709'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station / Bahnhofstrasse', 74.0, 103.8), ('Station building (forecourt)', 55.9, 86.4), ('Bahnhofstrasse (west)', 25.0, 88.0)],
    nds(('bus_cross', 67.5, 96.8)), wl(-1, 639303856, 120856969), wu('-1;0', 916940754, 916940755), wd('-1;0', 120856970), wl(0, 283274173),
    wt(443909109, 687379310, highway='unclassified'), dr(695994909),
    fw([6535467282, 'bus_cross', 6535467281, 6535542697, 8516369479, 6535542694], [4414271617, 'bus_cross']),
    ground=[[57.2, 109.8, 0], [94.9, 134.5, 0], [51.7, 91.5, 0]],
    stop_names=[[73.6, 106.7, 'Rafz, Bahnhof (west bay)', 'bus'], [94.6, 125.5, 'Rafz, Bahnhof (east bay)', 'bus']])
S('rapperswil', 'Rapperswil SG', (8.816514, 47.224579), (47.221, 8.8105, 47.228, 8.823), (-175, -72, 245, 105),
    ['8503110', '8576090', '8591746'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Platforms & streets')},
    [('Bahnhofplatz (north stairs)', 51.9, 49.9), ('Bahnhofplatz (north ramp)', 75.8, 77.8),
     ('Bahnhof Süd (south ramp)', 100.1, -61.8, -0.31), ('Fischmarktplatz (west underpass)', -24.5, 77.3)],
    nds(('up_n_turn', 55.7, 55.0)), wl(-1, 1240398617, 1240398615, 1240398613, 643269708, 443444984),
    wu('-1;0', 39363185, 147712610, 147712603, 147712605, 147712611), wu('-0.67;0', 241613347), wu('-1;-0.55', 1318856632),
    wu('-0.55;0', 147712615), wd('-1;-0.31', 1240398612, 1302230541), wd('-0.62;-0.31', 1302230544), wl('-0.62', 1302230543),
    wl('-0.31', 255549627, 301254444, 330197486, 323626425, 762680431, 35177096, 308577271, 308577270, 1138075099, 330197487),
    wl('-0.82', 193102051), wd('-0.82;0', 193102050, 242315922), wu('-0.82;0', 225140091),
    dr(588727034, 588907934, 906509806, 906579001, 588727030, 588727031, 588727032, 588727035, 906500763, 906554193, 906579002, 443444985),
    ft(-1, [4410281080, 4410281085, 4410281088, 4410281090, 11524415067, 4410281093, 'up_n_turn'], covered='yes', tunnel='passage'),
    fu('-1;-0.67', ['up_n_turn', 471611597, 471611598], covered='yes', tunnel='passage'),
    wy([4528903158, 12060931600, 12060931599], bus='yes', highway='platform', level='-0.31', pt='platform', uic='8591746'),
    fw([7126509987, 392903317]), ft('-0.31', [2497099111, 7126462852]),
    area_names=[(62, 10, -1, 'Main underpass'), (-31, 62, -0.82, 'Bahnhofstrasse underpass')],
    spots=[(25.0, -58.0, -1.4), (60.0, -55.0, -1.4), (87.4, -54.4, -1.4), (124.4, -65.5, -1.4), (170.0, -40.0, -1.4), (65.0, -65.0, -1.4),
        (60.0, -70.0, -1.4), (35.0, 62.0, -0.5), (69.0, 75.0, -0.5), (-34.0, 76.0, -0.8)])
S('renens', 'Renens VD', (6.57892, 46.53742), (46.533, 6.5715, 46.542, 6.5865), (-195, -180, 220, 170),
    ['8501118', '8530749', '8511875'], {-1: (-5.9, 'Underpass'), 0: (0.0, 'Street level'), 1: (6.8, 'Rayon Vert')},
    [('Place de la Gare (east underpass)', 32, -79), ('Place de la Gare (Rayon Vert south)', -43, -34),
     ('Place de la Gare (Rayon Vert lift)', -66, -16), ('Rue de Crissier (Rayon Vert north)', 47, 62, 0.39),
     ('Avenue du 14-Avril / Route de Bussigny', -100, 118)],
    nt(9929807762, 9929807766, 9929807767, 11831001319, access=None), nt(8489426345, level='-1;0'), nt(6799506425, local_ref='K'),
    wl('-1;0', 1267795997), wl('0;1', 915432420), wt(1267796000, incline='down'), wt(1267796001, conveying='backward', incline='down'),
    wl('0.32', 1083545335), wl('0.32;0', 1016197307, 1083545336), wl('0;0.32', 1083545337, conveying='forward'),
    wl('0.32;1', 913886515, 1083545334), wl('0.39;1', 913886514), wl(0, 1342112812), dr(620240920, 133730215, 1083560372, 1083560376,
        1083560377, 916895477, 913891291, 1055799654, 1055799656, 1055799657, 1369034529, 1547824373),
    fu('-1;0', [5860237060, 292182762, 1444557005], layer=-1),
    modes_from_osm=True, extent_cut=[[65, 50, 220, 170]], area_names=[(58, -48, -1, 'Underpass'), (-32, 18, 1, 'Passerelle Rayon Vert')],
    spots=[(37.0, 58.5, 2.4), (42.1, 66.3, 2.9), (45.9, 85.1, 3.6), (-85.8, 108.3, 1.8), (-150.1, 149.2, 0.3), (91.1, -133.8, -1.7)],
    stop_names=[[-103, 34, 'Renens-Gare (m1)', 'train'], [91, -134, 'Renens VD, gare (east)', 'bus']],
    skip_edges=[['8530749', 23.7, 31.0, 'duplicate ATLAS edge A north of track 7 with no OSM stop or track'],
        ['8530749', 6.9, 38.7, 'duplicate ATLAS edge A on platform 7 edge with no OSM stop or track']],
    stop_areas=[['8530749', 'Renens-Gare (m1)', -55, 8, 'the north M1 platform (rel 12424886) reached by the Rayon Vert stairs'],
        ['8530749', 'Renens-Gare (m1)', -75, 10, 'the south M1 platform (way 913890275)']])
S('reutlingen', 'Reutlingen', (8.75312, 47.52901), (47.52521, 8.74762, 47.53281, 8.75862), (-140, -108, 134, 120),
    ['8506036'], {-1: (-6.0, 'Underpass'), 0: (0.0, 'Platform')},
    [('Randbühlstrasse (south-west)', -91.6, -68.4, -0.3), ('Randbühlstrasse (north-west)', -116.7, 110.8),
     ('Randbühlstrasse (north-east)', 35.4, 82.3), ('Reutlingerstrasse (west stairs)', -133.1, 71.6, -0.21)],
    wl(-1, 37135030, 902581779, highway='footway'), wd('-1;0', 96321318), wl(0, 96321343, 1246005564), wu('-1;0', 56305102),
    wl(0, 1246005561, name='Etzwilerstrasse'), wu('-0.21;0', 96413434), dr(37135029, 96413109, 50336308, 37140513, 1230292217, 37135026,
        96413014, 96412943, 96413199, 1246002821, 50436292, 50436328, 50436329, 37135027, 37135241, 650568045),
    wy([8383220186, 641263432, 1116370968, 432490269, 432490270], highway='residential', incline='up', level='-1;0',
        name='Randbühlstrasse'),
    wy([432490270, 1116372586, 432490271, 641891497, 432490272, 432490265], highway='residential', level=0, name='Randbühlstrasse'),
    wy([1117289719, 11583758352, 639544014], highway='residential', incline='down', level='-0.30;-0.37', name='Randbühlstrasse'),
    wy([639544014, 1117290756, 432490266, 11583758360, 1117287297, 432490267], highway='residential', incline='down', level='-0.37;-1',
        name='Randbühlstrasse'), fu('-0.37;0', [639544014, 11583758353, 1117289202, 1117286628]), fw([1117286628, 1117289038, 639544015]))
S('rheinfelden', 'Rheinfelden', (7.79173, 47.55089), (47.5475, 7.785, 47.5545, 7.7985), (-198, -98, 250, 134),
    ['8500301', '8572249'], {-1: (-4.0, 'Bahnhofsunterführung'), 0: (0.0, 'Platform 3/4 & Bahnhofplatz')},
    [('Bahnhofplatz (station building)', 28, 49), ('Bahnhofstrasse (north underpass)', 40, 53),
     ('Feldschlösschenstrasse (south underpass)', 21, -19), ('Bahnhofstrasse (east underpass)', 229, 119)],
    wlw(0, 183174162, uic='8500301'), wlw(0, 183174149, highway='pedestrian', pt=None, railway=None),
    wlw(0, 827890037, 827890040, 827890041, 827890042, uic='8572249'), wlw(-1, 39323948, 43919942),
    wu('-1;0', 1217899199, 639114522, 39346300), wuw('-1;0', 639114523, 39323937, 226108939), wd('0;-1', 43920303),
    w0(54569499, 827890039, 43920291, 39323930, 38420064, 827890026, 34993556, 34993561, 54569497), dr(1217899198, 39323973, 39694503,
        39323938, 173088406, 936371147, 1504682990, 1504682991, 1504682992, 1504682993, 1504682994, 41916866, 41916899, 41916891,
        1061374764, 1217899200),
    fw([558575957, 475946595, 558574491, 558574802, 7728864248, 10238015024, 7728864249, 7728864254, 7728864255], [558574802, 410436323],
        [7728864248, 410436323], [7728864254, 7728864256, 7728864258, 7728864259, 983964740], [7728864255, 7728864257, 983964740],
        [7728864258, 7728864252], [471124489, 471123360, 454141555]), fu('-1;0', [471124629, 471125039, 475946595]),
    tn(-1, [558576164, 2349658505], layer=-1),
    extent_cut=[[-198, 30, -90, 134], [-198, 72, 20, 134], [-198, -98, -20, -45], [95, -98, 250, 20], [130, -98, 250, 62]],
    area_names=[(51, 23, -1, 'Bahnhofsunterführung')])
S('richterswil', 'Richterswil', (8.70648, 47.20929), (47.2061, 8.7017, 47.2125, 8.7113), (-125, -195, 135, 145),
    ['8503207', '8576106'], {-1: (-3.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Bahnhof)', 90, -160), ('Chrüzweg (forecourt)', 22.0, -111.0), ('Strandweg (underpass)', 69.3, -62.2, -0.89),
     ('Strandweg north-west', -64.5, 93.4)],
    wl('-0.89', 293344131), wl('-0.89;-1', 25558932), wl(-1, 819517695, 42886324, 819517694, 47288760, 44819712),
    wl('-0.89;-0.66', 293344132), wl('-0.66;0', 293344135), wl(0, 293344136), wu('-1;-0.71', 44819713), wu('-0.71;0', 44819714),
    wl('-0.71;0', 44819716), wl('0;-1', 44819711), wd('-1;0', 819517693), wl('-1;-0.31', 819517692), wl('0;-0.31', 119925772),
    dr(293344133, 25809109), ft(None, [242334823, 281509807, 8617791908, 281509808, 1139552931, 281509809], name='Strandweg'),
    fd('-0.17;-0.89', [281509809, 2969360501], name='Strandweg'),
    level_height=4.0, area_names=[(62, -75, -1, 'Underpass'), (42, -95, -1, 'Sunken forecourt')],
    spots=[(52.5, -29.0, -1.0), (-12.1, 38.2, -1.5), (-64.5, 93.4, -0.5)], ground=[[90, -160, 0], [75, -100, 0]])
S('rikon', 'Rikon', (8.796815, 47.4447), (47.4412, 8.79181, 47.4482, 8.80182), (-105, -82, 112, 82),
    ['8506005', '8580793'], {-1: (-4.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Tösstalstrasse / Bus stop (forecourt)', -10.4, 35.7, -0.13), ('Tösstalstrasse (north sidewalk)', -1.9, 45.3, -0.16),
     ('South side (along tracks)', -43.1, 12.3), ('Neschwilerstrasse (south-east crossing)', 106.1, -65.3, 0.07)],
    nds(('toss_n1', -26.5, 54.4), ('toss_n2', -10.8, 49.0), ('toss_n_bus', -1.9, 45.3), ('toss_s_bus', -4.9, 37.8)), wl(-1, 662842830),
    wu('-1;0', 639112536, 639112540), wt(230516308, highway='footway'), wt(761479754, 715189614, name='Tösstalstrasse'),
    dr(639112534, 921628282, 34546050, 34755282, 35726713, 35735207, 100495145, 103635425), ft(None, [6204993005, 6022652323, 7114575120]),
    ft(None, [1218761709, 307817573, 427963926, 259795332], name='Neschwilerstrasse'),
    ft(None, [6721954269, 'toss_n1', 'toss_n2', 'toss_n_bus'], [7114575117, 'toss_s_bus'], name='Tösstalstrasse'),
    spots=[(-13.7, 30.6, -0.7), (-10.4, 35.7, -1.1), (-4.7, 33.5, -1.3), (-1.9, 45.3, -1.2), (-26.5, 54.4, -1.3), (-59.5, 65.6, -1.2),
        (-71.3, 63.7, -1.2), (-81.7, 58.8, -1.0), (-89.5, 46.7, -0.9), (-43.1, 12.3, -0.5), (4.6, -12.8, -0.2), (71.6, -57.6, 0.4),
        (106.1, -65.3, 0.9), (97.2, -76.7, 1.2)])
S('romanshorn', 'Romanshorn', (9.37953, 47.56407), (47.559, 9.371, 47.5695, 9.388), (-62, -196, 134, 262),
    ['8506121', '8587195', '8506112', '8506346'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms, Bus & Harbour')},
    [('Bahnhofplatz (station building)', -27, 160), ('Bahnhofplatz South (Bus B/C & underpass)', -28, 115),
     ('Neustrasse (Bus A)', -42, 132), ('Harbour promenade (east underpass)', 19, 129), ('Romanshorn (See) (ferry pier)', 55, 131),
     ('Romanshorn Autoquai (car ferry)', 115, 69)],
    mvs((2052009852, 7.6, 115.25), (2052009848, 8.1, 88.82)), nds(('bus-a', -41.6, 132.0), ('bus-b', -28.0, 99.0), ('bus-c', -24.5, 77.6)),
    wlw(0, 243536521, 193925829, 193925831, uic='8506121'), rt(15071500, level=0, uic='8506121', wheelchair='yes'),
    wlw(-1, 194692356, tunnel='yes'), wuw('-1;0', 194697407, width='2.5'), wu('-1;0', 193925832, bridge=None),
    wuw('-1;-0.5', 1303814651, layer=None), wlw('-0.5', 194697410, layer=None), wd('0;-0.5', 194697408),
    wuw('-0.5;0', 969744721, bridge=None, layer=None), wlw(0, 971091204, 1273686263, 1126087991, layer=None), wu('-1;0', 194692355),
    wu(0, 194692354, highway='steps'), wl(0, 982305410, 982305411, 1126087994, 1147273626, 1071205184, 194831405, 1115000917, 1115000918,
        428231136, 194826611, 194826608, 967104367, 1126087990, 1147273627, 1126087992, 1126087993), w0(983693976),
    dr(193925824, 1108635732, 977570132, 971347741, 564262871), wy([[-41.8, 125.0], 'bus-a', [-41.6, 139.0]], bus='yes', highway='platform',
        level=0, local_ref='A', name='Romanshorn, Bahnhof', pt='platform', ref='A', uic='8587195'), fw(['bus-a', 7195691215],
        ['bus-a', 8912410876], ['bus-b', 1869748897], ['bus-b', 8913250395], ['bus-b', 7195691211], ['bus-c', 8913250395],
        ['bus-c', 8913250394], [385707096, 10729749498], [8947359177, 9026977725]), wy([[-27.8, 92.5], 'bus-b', [-28.2, 105.5]], bus='yes',
        highway='platform', level=0, local_ref='B', name='Romanshorn, Bahnhof', pt='platform', ref='B', uic='8587195'),
    wy([[-25.0, 73.0], 'bus-c', [-24.0, 82.0]], bus='yes', highway='platform', level=0, local_ref='C', name='Romanshorn, Bahnhof',
        pt='platform', ref='C', uic='8587195'), fd('0;-1', [10729749498, 385707097]),
    wy([9026977722, 287543777], boat='yes', highway='platform', level=0, name='Romanshorn Autoquai', pt='platform', uic='8506346'),
    wy([2051987250, [18.0, 165.0], 1121629777], highway='pedestrian', level=0),
    modes_from_osm=True, extent_cut=[[35, -196, 134, 15], [68, 145, 134, 262], [-62, -196, -38, 70], [-62, 200, -25, 262]],
    area_names=[(4, 115, -1, 'Underpass'), (20, 130, 0, 'Harbour promenade')])
S('romont', 'Romont FR', (6.911932, 46.693812), (46.6883, 6.9039, 46.6993, 6.9199), (-145, -135, 165, 188),
    ['8504023', '8570465'], {-1: (-4.4, 'Underpass & Chemin Sous-Gare'), 0: (0.0, 'Platforms, Forecourt & Bus')},
    [('Place de la Gare (station building)', 11.7, -38.9), ('Avenue de la Gare (Bus A / forecourt)', 26.5, -46.2),
     ('Avenue de la Gare (Bus B)', 44.5, -47.6), ('Chemin Sous-Gare (NW underpass)', -19.1, 36.9, -1)],
    wlw(0, 230505088, ref='1', train='yes', uic='8504023'), rt(9059165, level=0, ref='2;3', train='yes', uic='8504023', wheelchair='yes'),
    rt(9059166, level=0, ref='4;6', train='yes', uic='8504023', wheelchair='yes'), wlw(-1, 508090211, layer=None), wlw('-0.45', 1203151630),
    wu('-0.45;0', 1203151631), wlw('-0.23', 1203449080), wu('-0.23;0', 1203449081), w0(1203449082, 1203151625, 1203151626, 1203151633,
        1205485011, 1205485012, 1205485013, 1205485014, 938716358, 938716359, 1578787326, 1578787333, 1367403773, 1582410056, 992414982,
        1582410084, 1263479167), wu('-1;0', 508090210, 508090209), wuw('-1;-0.86', 508090208), wuw('-0.86;0', 508090206),
    wuw('-1;-0.55', 508090207), wuw('-0.55;0', 508090205), nt(983848787, highway=None, pt=None),
    wlw(0, 938716363, bus='yes', name='Romont FR, gare', ref='B', uic='8570465'),
    dr(508090212, 193448227, 1203151628, 1263479166, 1263479168, 992414978, 992414980, 1421341901, 120704258, 1582410083),
    tn(-1, [4974666034, 4974666035, 4974666040], indoor='yes', layer=-1),
    tn('-1;-0.53', [4974666034, 4974666041], incline='up', indoor='yes', layer=-1), fu('-0.53;-0.45', [4974666041, 11153445916]),
    fu('-0.45;-0.23', [11153445916, 11153445908]),
    fu('-0.23;0', [11153445908, 11153445909, 11155690352, 11153445910, 11155690353, 11153445911, 11153445912, 11153445913]),
    wy([8696191319, 8696191317, 8696189894, 8696189896], bus='yes', highway='platform', level=0, name='Romont FR, gare', pt='platform',
        ref='A', uic='8570465'), fw([8696191523, 14374351612], [8696191524, 14374351608]),
    credits=['© swisstopo', 'Mensuration officielle Canton de Fribourg'],
    extent_cut=[[54, -135, 165, -35], [82, -35, 165, 18], [110, 18, 165, 85], [38, -135, 165, -90], [-145, 50, -25, 188],
        [-25, 95, 50, 188]],
    area_names=[(6.0, 9.0, -1, 'Underpass')])
S('rorschach', 'Rorschach', (9.50572, 47.47784), (47.473, 9.497, 47.4825, 9.515), (-182, -112, 265, 82),
    ['8506311', '8577228', '8591810'],
    {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz'), 1: (19.8, 'Skybridge & Hauptbahnhof Süd')},
    [('Bahnhofplatz (station building)', -45, 33), ('Bahnhofplatz East (Bus)', 7, 35),
     ('Churerstrasse North (lakeside underpass)', -48, 68), ('Promenadenstrasse / Hauptbahnhof Süd (skybridge)', -32, -91, 1)],
    nds(('bus-bp', 6.8, 35.2)), rt(13345006, layer=None, level=0, uic='8506311', wheelchair='yes'),
    rt(13345005, 13345348, level=0, uic='8506311', wheelchair='yes'), nt(984723911, wheelchair='yes'),
    wlw(-1, 1423815918, 1423815921, tunnel='yes'), wuw('-1;0', 100663580, 100710047, 100710050, 100663572),
    wu('-1;0', 639101223, 639101224, 639101225, 100663563), wlw(0, 156124210, highway='footway'), wdw('-0.18;-1', 973506235),
    wlw('-0.18', 995447103, 973506236), wdw('0;-0.18', 227657616), nt(9186749864, level='-1;1', wheelchair='yes'), wu('-1;1', 1442093521),
    wlw(1, 329276736, 973525329, 1442093522, 973523671, 973523670, 880791466, 1331619412, 973948004), wl(0, 995447104, 995447105, 995447106,
        995447107, 995447108, 642493295, 642493296, 642493297, 642493298, 642493299, 642493300, 994832353, 994846794, 1138026754,
        1182396751, 973500383, 973500384, 973506231), dr(973506234, 995447102, 327387252, 327387253, 120294259, 58725093, 973948005,
        973956378, 1331621451, 1331621449, 1350922841, 1331618166, 973948003, 1331618156, 1331619413, 1311449848, 1311449849, 1331598970,
        1331598971, 1331598972, 1331598973, 1331598974, 1331598975, 1331618137, 1508292913, 88519962, 428472894, 120296454, 330040803),
    wy([[2.0, 35.8], 'bus-bp', [11.5, 34.6]], bus='yes', highway='platform', level=0, name='Rorschach, Bahnhofplatz', pt='platform',
        uic='8577228'), fw(['bus-bp', 9192050519], ['bus-bp', 9186599572], [1163736315, 2362950292], [9009965420, 2362950292],
        [9009945412, 13722748636, 9186599575, 9186599574, 9186599573, 9186599572, 9010016961, 9192050522, 9192012315],
        [9186463242, 13202629005, 13202629004, 9192050521, 9192012311, 9192012314]),
    fd('0;-0.18', [9192012315, 4879012626], [9192012314, 9192012313]),
    ft('-0.18', [4879012626, 9010016964, 1163736606], [9192012313, 9192012312, 9010016960]), wy([[-17.5, -86.5], 984720925, [-8.0, -83.5]],
        bus='yes', highway='platform', level=1, local_ref='A', name='Rorschach, Hauptbahnhof Süd', pt='platform', ref='A', uic='8591810'),
    wy([[9.2, -93.8], 984725372, [18.8, -89.8]], bus='yes', highway='platform', level=1, local_ref='B', name='Rorschach, Hauptbahnhof Süd',
        pt='platform', ref='B', uic='8591810'),
    modes_from_osm=True, extent_cut=[[-182, -112, -55, -36], [38, -112, 265, -36], [55, 44, 265, 82], [-182, 44, -108, 82]],
    area_names=[(-42, 0, -1, 'Underpass'), (-35, -70, 1, 'Skybridge (Passerelle)')])
S('rotkreuz', 'Rotkreuz', (8.430856, 47.14204), (47.1395, 8.426, 47.1446, 8.4365), (-220, -118, 276, 128),
    ['8502202', '8588626', '8573081'], {-1: (-4.0, 'Underpasses'), 0: (0.0, 'Platforms & Bus'), 1: (7.2, 'East Passerelle')},
    [('Bahnhofsplatz (station building)', -10, -40), ('Bahnhof Süd (Bays C–D)', -34, -56), ('Dorfplatz (south underpass ramp)', 17, -101),
     ('Bahnhof Nord (Bays A–B)', -36, 48), ('Suurstoffi (East Passerelle north)', 101, 109), ('Dorfmatt (East Passerelle south)', 117, 7),
     ('Kreuzplatz (West underpass south)', -210.4, -94.5, -0.2), ('Binzmühlestrasse (West underpass north)', -159, 2)],
    nds(('wup_n0', -172.0, -22.0)), wlw(0, 32765978, uic='8502202'), rt(7797589, 7797588, level=0, uic='8502202', wheelchair='yes'),
    wlw(-1, 32266984, 1240432129), w0(1240432128), wu('-1;0', 29033621, 74665649, 73498348, 73498349), wuw('-1;0', 73498345, 73498346),
    nt(11524697772, level='-1;0', wheelchair='yes'), wd('0.5;0', 757272601), wlw(0, 1332598210, incline=None, layer=None),
    wlw(1, 1332598209), wd('1;0', 714478053, 714478054, 757272602),
    nt(6716073373, 6716073374, 6716073376, 7036154265, level='0;1', wheelchair='yes'), wdw('0;-0.20', 42557220),
    wlw(0, 1372092448, 34023155, uic='8588626'), wlw(0, 773763163, 138648527, uic='8573081'),
    wl(0, 74666538, 74666539, 197351475, 545890049, 73492065, 421756132, 73492053, 73492054, 1103757786, 714478051, 1488025054, 1488025055),
    dr(34627376, 1332903878, 1332903877, 714478052, 25146781, 700316873, 25146780, 42722917, 39526895, 1332903926, 39526894, 1332903927,
        42722918, 1332903919, 1332903920, 1332903921, 1332903896, 1332903899, 1332903903, 1332903906, 1332903911, 1338806992, 46432378,
        38364731, 29462786, 94509354, 34022889, 288275018, 321709657, 1332903885), fd('0;-1', [593841199, 11300061162], covered='yes'),
    tn(-1, [11300061162, 402520107, 508483491, 319291304], layer=-1),
    ft(1, [7071851658, 6716073373, 6716073374, 6716073376, 12328494779, 7071851654], bridge='yes', layer=1),
    wy([7071851654, 7071851655], highway='steps', incline='down', layer=1, level='1;0.5'),
    ft('0.5', [7071851655, 7071851656, 12328494780], layer=1), fw([6716073373, 7071851657], [7036154265, 873712439],
        [7036154265, 313764539, 313764538], [10132963505, 870958854, 870958855, [14.0, -17.0]],
        [531436030, 869949635, 7036202124, 7036202123, 593841199], [12705081236, 11524697772], [12705081236, 4214907230],
        [389903908, 319291313], [389903908, 13086483550], [6576564800, 473550512], [888071682, 7222423122, 6576564788],
        [6644219968, 7222423121, 6576557743]), ft(0, [888519534, 572127948, 870958853, 870958851, 508483491], covered='yes'),
    tn(-1, ['wup_n0', 473550552, 473550549, 274059727], foot='designated', layer=-1),
    fd('0;-1', [274059729, 12331249420, 6576557727, 'wup_n0'], foot='designated'),
    fu('-1;-0.20', [274059727, 531435984], foot='designated'), ft('-0.20', [531435984, 2607768919, 572127822], foot='designated'),
    fu('-1;0', [473550552, 534287881, 12331249429, 473550551], [473550549, 534287885, 12331249430, 473550550]),
    modes_from_osm=True, extent_cut=[[-220, 45, -110, 128], [136, -118, 276, -10], [-160, -118, -60, -75]],
    area_names=[(-18, -5, -1, 'Main underpass'), (-185, -46, -1, 'West underpass'), (111, 51, 1, 'East Passerelle')])
S('ruemlang', 'Rümlang', (8.53354, 47.45373), (47.4505, 8.5288, 47.4569, 8.5383), (-125, -145, 120, 140),
    ['8503311', '8573241'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz', -43.5, -8.0), ('Bus stop (Bahnhof)', -60, 22), ('Klotenerstrasse (underpass)', 28.1, -0.3, -0.61)],
    wl(-1, 10656496, 754014032), wd('-1;-0.61', 1163798924), wl('-1;0', 117361350), wu('-1;0', 639097885), wl('-1;-0.74', 362356271),
    wl('-0.74;-0.39', 1281372472), wl('-0.39;0', 757540370), wu('-0.39;0', 753893438), wt(47844338, highway='footway'),
    level_height=4.0, extent_cut=[[40, -20, 120, 140], [-125, -145, -30, -55]])
S('rueschlikon', 'Rüschlikon', (8.55484, 47.30754), (47.3041, 8.5506, 47.3103, 8.5594), (-108, -215, 85, 140),
    ['8503201', '8590771'], {-1: (-4.8, 'Underpass'), 0: (0.0, 'Street level'), 1: (6.4, 'Nidelbadstrasse')},
    [('Bahnhofstrasse (station building)', 47.4, -33.4, -0.23), ('Bahnhofstrasse (ramp to the north underpass)', -26.0, 109.3, -0.2),
     ('Pilgerweg (north underpass)', 16.4, 95.2, -1), ('Weingartenstrasse', -32.2, 71.4)],
    wd('-0.88;-0.81', 111694189), wu('-0.88;-0.2', 111694146), wl('-0.81;0', 111694138), wd('-0.81;0', 1260735565),
    wl('-0.18', 111694116, 111694156, 111694184), wl('-0.18;0', 111694096, 111694186, 111694126), wu('-0.18;0', 1091391710),
    wl('-0.33;-0.18', 1091391709), wl('-0.33', 111694191), wl('-0.88;-0.33', 1091391708), wl('-0.94;-0.2', 224889261),
    dr(111694142, 111698547, 111698548, 111698532, 639097755, 111698542, 111694108, 1090605255, 1090674306),
    tn('-1;-0.88', [1271958490, 1271958584, 9971954314, 2337328406, 2800588530], incline='down', layer=-1),
    ft(None, [9971954316, 2337328405]),
    level_height=4.0, extent_cut=[[-108, -215, -58, 72], [-58, -215, 8, -100], [-108, 122, -35, 140]],
    spots=[(-44.2, 94.3, 0.3), (-52.4, 92.9, 1.5), (-62.5, 105.0, 2.0), (-84.1, 121.5, 5.0), (-92.8, 130.7, 6.0), (-63.5, 96.6, 1.9),
        (-80.6, 96.2, 3.6), (-91.4, 92.2, 6.4), (-91.7, 82.6, 6.7), (-99.6, 110.4, 5.9), (-99.1, 90.6, 6.5), (19.3, 35.5, -1.7),
        (47.4, -33.4, -1.5), (61.9, -67.7, -1.7), (34.9, -32.2, -1.2), (41.5, -68.0, -1.1), (9.7, 98.1, -4.3), (-0.8, 86.8, -2.5),
        (21.9, 79.4, -5.1), (40.3, 30.4, -5.3), (26.0, 19.2, -2.8), (-1.4, 108.5, -3.3), (-12.3, 111.5, -2.3), (-19.4, 134.3, -1.4),
        (-9.5, -0.1, -0.6), (-19.4, 31.3, -0.7)])
S('rueti', 'Rüti ZH', (8.85408, 47.26048), (47.2565, 8.8476, 47.2645, 8.8606), (-150, -150, 170, 130),
    ['8503121', '8576103'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station', 40, -40), ('South side (west underpass)', -22, -1), ('Haltbergstrasse (west underpass)', 7, 34, 0.22),
     ('Caspar-Honegger-Strasse (west underpass)', -28, 46, -0.58), ('North-east side (east underpass)', 155, -71)],
    wl(-1, 351188949, 351940889, 1540281838, 351940886), wt(1120841684, 351940885, highway='footway'), dr(24977099), tn(-1,
        [14024386796, 3577412069, 3577412068, 14024386789, 14024386788, 14024386787, 3577412071, 348273227], foot='designated', layer=-1),
    level_height=4.0, area_names=[(-16, 20, -1, 'West underpass'), (118, -63, -1, 'East underpass')],
    spots=[(-28, 46, -2.6), (-40, 70, -2.7), (-35, 55, -0.7), (7, 34, 1.0), (16, 20, 1.4), (40, 37, 3.4), (60, 30, 4.8), (100, 20, 3.9),
        (139, 33, 3.8), (155, -71, 0.1), (170, -60, 1.1), (-50, 0, -2.1), (-30, -5, -0.9)],
    ground=[[40, -40, 0], [86, -86, 0], [120, -90, 0], [0, -40, 0]])
S('saalsporthalle', 'Zürich Saalsporthalle', (8.52207, 47.35782), (47.3566, 8.5198, 47.359, 8.5242), (-132, -97, 55, 113),
    ['8503087', '8591329'], {-1: (-4.6, 'Street level'), 0: (0.0, 'Platforms')},
    [('Allmendstrasse (underpass)', -11, -28, -1), ('Sihlcity', 31, 26, -1)],
    wl(-1, 80651703, 80651701, 80651704), nt(940723084, 9038928556, layer=None, level=None), wl('0;-1', 976778066),
    wl(0, 976778065, 1003502196, 1003502194), wl('-0.54', 976778064), wl('0;-0.52', 30612337), wl('-0.52', 1003502195, 1573749958),
    nt(11073677518, 11073677519, 9050382392, level=None), wt(1155346046, level=None), wl('-0.52;-1', 80651702), wl('-1;-0.5', 110895885),
    wl('-0.5', 1003502193), wl('-0.5;0', 1003502192), wl('-0.46;-0.72', 214071235), wl('-0.72', 1003503596, highway='footway'),
    wl('-0.72;-0.98', 1003503595), wl('-0.98', 1003503594, highway='footway'), wl('-0.98;-1.24', 1003503593), wl('-0.57', 755835759),
    wl('-0.43', 496914397), wl('-0.55', 496914396), dr(110895887, 976778063), fu('-0.52;-0.39', [1264808489, 1264808482, 1264808481]),
    fu('-0.39;0', [1264808481, 338491911]), ft(None, [9038928551, 9038928550]),
    layers=LAYERS_3, extent_cut=[[28, 34, 55, 113]],
    spots=[(31, 26, -2.6), (61, 31, -2.5), (25, -62, -2.0), (5, -76, -2.2), (-19.1, -90.6, -2.4), (-29.0, -66.8, -2.8), (-35, -56, -3.5),
        (-45, -32, -4.3), (-53, -53, -3.1), (-60, -85, -2.1), (-66, -67, -1.7), (-87, -63, -1.6), (-90, -41, -2.3), (-112, -73, 0.4),
        (-128, -80, 1.1), (-131, -68, 0.9), (-47, -8, -5.0), (-54, -13, -4.6), (-83, 14, -2.0), (-130, 25, -1.6), (-135, 16, -1.6),
        (-123, 9, -1.8), (-115, 3, -1.9), (-120, -4, -2.0), (-106, -14, -2.2), (-98, -9, -2.4), (-92, -13, -2.6), (-98, -18, -2.6),
        (-85, -17, -2.8), (-80, -20, -3.0), (-75, -22, -3.3), (-68, -34, -3.2), (-79, -31, -3.0), (-66, -24, -3.5), (-129, 40, -1.8),
        (-123, 44, -1.9), (-119, 60, -2.1), (-82, 69, -2.2), (-75, 85, -2.3), (-88, 79, -2.3), (-67, 78, -2.1), (12, 58, -1.8),
        (-60, -14, -4.2), (-72, -14, -3.7), (-62, 5, -1.8), (-39, 2, -5.7), (-32, 34, -6.8), (-36, 19, -2.1), (-43, 64, -2.2),
        (-52, 88, -5.2), (-4, 103, -1.9), (-6, 75, -1.9)])
S('saland', 'Saland', (8.853865, 47.39459), (47.39179, 8.84987, 47.39739, 8.85787), (-40, -145, 72, 108),
    ['8506009', '8583693'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Tösstalstrasse / Bus stop (northbound)', 57.2, -73.0, -0.11), ('Tösstalstrasse / Bus stop (southbound)', 51.6, -105.0),
     ('Tösstalstrasse (south crossing)', 41.5, -137.2), ('Tösstalstrasse (north path)', 14.1, 22.8)],
    wl(-1, 662914819), wl('-1;0', 662914818, 662914820), wl(0, 1408243695, 1477729205, 733960587),
    wl(0, 659910570, 1408243696, highway='footway'), wt(1408243703, 1408243694, 927530698, highway='footway'),
    wt(1408243704, 1552310913, 1408243698, 1408243700, 1408243701, 37882537, name='Tösstalstrasse'),
    dr(919725005, 1408243699, 1362062295, 1362062294, 1408243702, 941457110, 37881563, 31055293, 927530695),
    ft(None, [6022532000, 6178457136, 12942201103, 14122869939]), ft(None, [12942177390, 12942177391, 12942177392, [57.2, -73.0]],
        [14122869939, [51.6, -105.0], [47.9, -120.5], [46.2, -129.0], [44.8, -135.2], 6178457137], name='Tösstalstrasse'),
    spots=[(42.0, -55.0, -0.7), (40.8, -50.3, -0.8), (47.6, -52.6, -1.5), (57.1, -50.0, -1.4), (57.2, -73.0, -1.0), (50.7, -95.2, -0.7),
        (51.6, -105.0, -0.5), (41.5, -137.2, 0.0), (14.1, 22.8, -0.6)],
    stop_names=[[51.6, -105.0, 'Saland, Bahnhof (towards south)', 'bus'], [56.9, -73.0, 'Saland, Bahnhof (towards north)', 'bus']])
S('samstagern', 'Samstagern', (8.6864, 47.19127), (47.187, 8.68, 47.1955, 8.693), (-98, -56, 94, 92),
    ['8503286', '8576126'], {-1: (-3.5, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Stationsstrasse (north-west bus stops)', -61.8, 67.3), ('Stationsstrasse (station forecourt)', -17.4, 40.8),
     ('Samstagernstrasse (south-east bus bay)', 61.1, -3.7, -0.83)],
    nds(('island_ramp_top', 10.3, -8.4), ('p2_ramp_top', 11.5, -8.0), ('p1_mid', -23.2, 24.8)), wd('-1;0', 153854450),
    wu('-1;0', 434579863), wl(0, 153854452, 148450267, 148450596), wl(0, 853377522, 1086021516, highway='unclassified'),
    wt(853377541, highway='unclassified'), wt(30119094, highway='footway', oneway=None), dr(153854453, 153854447, 148450849, 9647578,
        27456982, 122666198, 1286785967, 30119137, 153869918, 153869920, 164761224, 164761225, 88020298, 122024120, 504832734, 550729214,
        1086021518, 1086021519), tn(-1, [1664844798, 1664844774]), fu('-1;0', [1664844774, 'island_ramp_top']),
    fw(['island_ramp_top', 'p2_ramp_top'], [1364470372, 'p1_mid', 12132152245, 1364470263, 12132152244, 12132152243, 1364470232],
        [1664844813, 'p1_mid'], [1615514424, 7960282189], [1615514422, 331906597], [1615519166, 7960282189], [1615519169, 331906597]),
    wy([2254651639, 7960261761, 1664844844], highway='unclassified', level=0),
    wy([1664844844, 7960261768, 75410205, 331893861], highway='unclassified'),
    extent_cut=[[-98, -56, -20, -10], [10, 45, 94, 92]], spots=[(44.9, -6.0, -2.2), (61.1, -3.7, -2.9), (80.0, -21.2, -3.0)],
    ground=[[-17.4, 40.8, 0]],
    stop_names=[[-72.6, 78.5, 'Samstagern, Bahnhof (westbound)', 'bus'], [-68.8, 67.4, 'Samstagern, Bahnhof (eastbound)', 'bus'],
        [59.0, 0.0, 'Samstagern, Bahnhof (south-east bay)', 'bus']])
S('sargans', 'Sargans', (9.44535, 47.04509), (47.041, 9.437, 47.0495, 9.454), (-275, -135, 190, 215),
    ['8509411', '8574614', '8595379'], {-1: (-4.0, 'Underpasses'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building)', -15, 25), ('Bus terminal (Bahnhofplatz)', -33, 65), ('Bahnhof Süd (Mühlweg)', -39, -71),
     ('East exit (P+Rail)', 92, 24), ('Ragazerstrasse (west underpass)', -208, 101, -1)],
    wu('-0.43;0', 642485096), wt(1447658560, wheelchair='yes'), wl(-1, 496368554, 496368563, 1447658564), wdw('0;-1', 496368552),
    wl('-0.71', 496368555), wu('-0.71;0', 496368557), wuw('-1;0', 1358870458),
    wl(0, 1524024386, 1524024387, 1524024388, 1476191025, 1395010711, 1447658568, layer=None), wt(1238886863, pt=None), dr(118325381,
        118605455, 1447658563, 118605456, 1447658562, 1238886864, 1524017193, 639096069, 1524017194, 193668423, 1524017195, 639096070,
        1524017197, 1238886862, 1524017196, 496368556, 211876666, 1447658570, 1447658565, 1524021896, 1524021897, 1238886866, 1463077447),
    fu('-1;-0.43', [1330863634, 1330863632]), ft('-0.43', [1330863632, 6048356824, 1330863633]), fu('-0.43;0', [1330863633, 1330860701]),
    fd('0;-1', [13891376711, 13282641685], [1333667310, 13282641680], [13891321038, 13891321037], [13891321027, 13891321062, 13282519697]),
    tn(-1, [13282641685, 13891376714], [13282641680, 13891376727], layer=-1),
    wy([13891321053, 13891321061, 13282519698], highway='steps', incline='down', level='0;-1'),
    stp('-1;0', [13282519693, 6022523226], [13282641689, 2218157238, 2218157236], [13282641696, 13282641690, 4880802557]),
    fu('-1;0', [13282519692, 13891321063, 13282519691]), fw([9811884048, 13420752563, 13420704982]),
    extent_cut=[[-275, 145, -35, 215], [95, 145, 190, 215], [-275, -135, -180, -35]],
    area_names=[(-16, -20, -1, 'West underpass'), (49, 45, -1, 'East underpass')])
S('schaffhausen', 'Schaffhausen', (8.6321, 47.69789), (47.693, 8.625, 47.703, 8.64), (-62, -108, 156, 212),
    ['8503424', '8503495', '8588887', '8510623'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofstrasse (main hall)', 45, 12), ('Bahnhofstrasse (south ramp)', 6, -37), ('Löwengässchen (north underpass)', 111, 70, -1),
     ('Bleicheplatz (west ramp)', -19, 126), ('Bahnhof Nord (north underpass)', 2, 180), ('Spitalstrasse (west exit)', -40, 27)],
    nt(3809734485, 3809905208, 11164719331, level=None), wl('-1;-0.86', 1222517724), wl('-0.86', 377611695),
    wl('-0.86;0', 377604057, 172527015), wl('-1;-0.30', 235987856), wu('-0.30;-0.20', 377313016), wd('-0.20;0', 377597105),
    wl(-1, 810248517, 4753710), wl('-1;0', 810248524, 755409816, 291491757), wl(0, 755409810, 1204596214), wt(377597096, local_ref='H'),
    dr(1168467611, 1168467621, 1569607305, 1069997773), ft(0, [11575220289, 3826200563, 3809916597], name='Spitalstrasse'),
    fw([13232336962, 6431093556], [7056246578, 6431093555]),
    extent_cut=[[124, -108, 156, 82]], area_names=[(70, 105, -1, 'Löwengässchen-Passage'), (-15, -5, -1, 'South underpass')])
S('schottikon', 'Schottikon', (8.810235, 47.50021), (47.49671, 8.80523, 47.50371, 8.81524), (-120, -52, 178, 36),
    ['8506035', '8595914'], {-1: (-3.5, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Stegackerstrasse (north)', 124.9, 14.4), ('Haldenstrasse', 164.0, 25.8), ('St. Gallerstrasse / Bus stop', 150.5, -28.7),
     ('Schottikerstrasse (platform 2)', 39.0, 8.0)],
    wl(-1, 497957622), wd('-0.86;-1', 1436798962), wl('-0.86', 1436798963, 1436798960), wu('-0.86;-0.46', 497957625),
    wl('-0.46', 1433538303), wu('-0.46;0', 1433538302), wl(0, 1436798964, 497957623), wu('-1;-0.86', 1436798961),
    wu('-0.86;-0.37', 1433538304), wl('-0.37', 497957624), wu('-0.37;0', 1433538305), wl(0, 37386288, layer=None),
    wt(1011489476, name='St. Gallerstrasse', oneway=None), wt(1011489468, highway='footway', name='St. Gallerstrasse', oneway=None),
    wt(712003920, name='St. Gallerstrasse'), ft(None, [2089430350, [161.3, -36.5]], name='St. Gallerstrasse'))
S('schwerzenbach', 'Schwerzenbach ZH', (8.65867, 47.38439), (47.3804, 8.6522, 47.3884, 8.6652), (-130, -130, 150, 110),
    ['8503127', '8576127'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station', 60, -15), ('Kornstrasse (underpass)', -5, -36), ('Bahnstrasse (underpass)', 0, 53),
     ('Widumstrasse (underpass)', 35, 47)],
    wl(-1, 587409551, 715294348, 1291918638, 10997880), wl('-1;0', 639089116),
    level_height=4.0, area_names=[(15, 5, -1, 'Underpass')], spots=[(-5, -36, -0.7), (35, 47, -0.6), (0, 53, -0.4)],
    ground=[[60, -15, 0], [80, -30, 0]])
S('schwyz', 'Schwyz', (8.63222, 47.0258), (47.0205, 8.626, 47.0315, 8.639), (-95, -252, 36, 222),
    ['8505006', '8505094'], {-1: (-3.3, 'Underpasses & Milchstrasse'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Bahnhofplatz (station concourse & bus terminal)', 0.8, 79.9), ('Bahnhofstrasse (east exit)', 8.6, 82.0),
     ('Milchstrasse (north underpass west)', -92.9, 183.1, -1), ('Kirchweg (north underpass east)', -37.5, 193.6)],
    wlw(0, 121668245, ref='1', train='yes', uic='8505006'), rt(13451078, level=0, ref='2;3', train='yes', uic='8505006', wheelchair='yes'),
    wlw(-1, 478575304, 121668248, indoor='yes', tunnel='yes'), wu('-1;0', 478575308), wuw('-1;0', 478575307),
    wu('-1;-0.43', 478575305, layer=None), wu('-0.43;0', 1003672966), wuw('-1;-0.64', 478581104, layer=None), wuw('-0.64;0', 478575306),
    wlw(0, 478581103, 642221680, layer=None), wlw(-1, 1466504125), wu('-1;-0.68', 1346899658, layer=None), wu('-0.68;0', 1466504106),
    wlw(0, 594475052, incline=None), wuw('-1;-0.91', 1466504124, layer=None), wuw('-0.91;0', 1003681900), wuw('-1;-0.93', 1003681902),
    wuw('-0.93;0', 1003681901), wlw(0, 1339425723, name='Bahnhofplatz'),
    wlw(0, 154996513, 154996516, bus='yes', local_ref=None, ref='AB', uic='8505094'),
    wlw(0, 154996517, bus='yes', local_ref=None, ref='C', uic='8505094'),
    wlw(0, 154996518, bus='yes', local_ref=None, ref='D', uic='8505094'),
    wlw(0, 154996521, bus='yes', local_ref=None, ref='E', uic='8505094'), w0(1003661297, 1030786965, 1030786966, 1123222309, 1123222310,
        1123222311, 1123222312, 1123222313, 1123222314, 1123222316, 1123222318, 121668247, 121668249, 1209509325),
    dr(71079896, 1003658192, 1016165508, 1209509324), ft(0, [6046634792, 1361325586], covered='yes'),
    fw([1361325586, 1674442253, 1674442260, 1674442274, 1674442287, 1674442295, 1674442301]),
    extent_cut=[[-95, -252, -62, 168], [-95, 198, -78, 222], [22, -252, 36, 45], [26, 95, 36, 222], [-20, 165, 36, 222]],
    area_names=[(-12, 70, -1, 'Central underpass'), (-70, 198, -1, 'North underpass')])
S('seebach', 'Zürich Seebach', (8.54392, 47.41859), (47.4172, 8.5419, 47.42, 8.546), (-140, -120, 140, 130),
    ['8503007'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Felsenrainweg (south)', 93, -11), ('Bahnhaldenstrasse (north)', 78, 30)],
    wl(-1, 114113608, 12163750), wl('0;-1', 923206062, 12163765), wl('-1;0', 568227895), dr(114118765, 31856773),
    tn(-1, [1293202665, 110284078, 110284079]), fu('-1;0',
        [110284079, 1293202690, 12087321183, 1293202705, 356652120, 12087321184, 1293202671, 356652121, 1293202694, 356652122, 356652123,
         356652124, 356652125, 12087321182, 356652126, 356652132]),
    level_height=4.0, layers=LAYERS_3, area_names=[(81, 0, -1, 'Underpass')])
S('selnau', 'Zürich Selnau', (8.53173, 47.37224), (47.3698, 8.5297, 47.3741, 8.5335), (-140, -190, 120, 175),
    ['8503090', '8591064'], {-2: (-14.7, 'Platform'), -1: (-5.4, 'Passage'), 0: (0.0, 'Street level')},
    [('Selnaustrasse (south stairs)', -27, -112), ('Sihl bridge (north end, lift)', 39, 96)],
    wl(-1, 110466508, 124668403), wl('0;-1', 110466504, 124668398), wl('-2;-1', 110466502), wl('-2;0', 110466507),
    wl(0, 1287656602, 1287656603, 110466511, 110466505), wl('-0.7', 1287656601, 1287656598, 1287656595, 1287656596),
    wl('0;-0.7', 1287656604), wl('-2;-0.7', 1287656597),
    level_height=4.0, layers=LAYERS_3, area_names=[(-25, -88, -1, 'Passage')],
    skip_edges=[['8591064', 9, -36, 'a tram edge at level -2 over the SZU platform, 14 m from any tram track']])
S('sennhof-kyburg', 'Sennhof-Kyburg', (8.760445, 47.464685), (47.46119, 8.75544, 47.46819, 8.76545), (-135, -95, 28, 132),
    ['8506003', '8508011'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Tösstalstrasse / Bus stop (north-west)', -106.8, 109.9, -1), ('Tösstalstrasse (west sidewalk)', -123.0, 106.2, -1),
     ('Station forecourt (Tösstalstrasse)', -24.6, 59.2, -0.14), ('North footpath (along tracks)', -9.0, 122.6)],
    wl(-1, 662714167, 785297599, 785297598), wu('-1;0', 785297597), wl('-0.77', 785297602), wu('-0.77;0', 785297601), wl(0, 785297600),
    wu('-0.90;-0.25', 947204736), wt(587159034, 28529073, highway='footway'),
    wt(732860567, 732860568, 947204737, 1552307331, 1552307334, 783374543, 947204733, name='Tösstalstrasse'),
    dr(662714165, 662714169, 611018315, 1020311782, 1020311783, 1236872911, 50887351, 587159037), fu('-1;0', [6204030194, 6204030193]),
    fw([6204030193, 6204030192]), fu('-1;-0.77', [6204030195, 7706971000, 7339986166]), fu('-0.77;-0.75', [7339986166, 6204030196]),
    fu('-0.75;-0.25', [6204030196, 6204030197, 8767875105]), ft(None, [8767875105, 7339986167]),
    ft(None, [5785979739, 5785979735, 5785979733, 5785979732, 11486358960, 5785979731, 9410568238], name='Oberzelgweg'),
    extent_cut=[[-135, -95, -35, 18], [-135, 18, -58, 60]],
    spots=[(-117.1, 105.1, -4.4), (-106.8, 109.9, -4.5), (-111.8, 122.2, -4.4), (-123.0, 106.2, -4.1), (-126.7, 89.0, -4.0),
        (-99.3, 96.2, -4.2), (-73.2, 83.1, -3.3), (-37.4, 65.1, -1.7), (-24.6, 59.2, -1.1), (-48.1, 53.4, -3.6), (-45.3, 27.6, -3.5),
        (-16.9, 46.4, -0.5), (-18.3, 69.8, -0.6), (-9.0, 122.6, -0.6)])
S('seuzach', 'Seuzach', (8.73935, 47.53557), (47.532, 8.734, 47.5395, 8.745), (-126, -132, 138, 128),
    ['8506020', '8576297'], {-1: (-3.9, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus bay (Seuzach, Bahnhof)', -1.5, -12.2), ('Stationsstrasse (bus stop, north-west)', -70.3, 37.4, -0.08),
     ('Stationsstrasse (south-west ramp)', -95.4, 41.6, -0.68), ('Bahnstrasse (north-east, 38 steps)', -28.6, 50.3, 0.54),
     ('Platform 2 (south-east)', 111.8, -105.5)],
    wl(-1, 116582462, 199042446, 139371451, 1479632942, 1479632943, 1478604817), wu('-1;0', 116582452),
    wl(0, 1157304439, 139371431, 744983820, 755328766, 315997018), wd('-1;0', 139371437, 755328765), wl('0.54', 116582464),
    wu('0;0.54', 913470726, highway='footway'), wu('-1;-0.43', 116582460), wu('-1;-0.68', 199042445),
    wl(0, 116582467, 1127561086, highway='footway'), wu('0;0.33', 764451998), wu('0.33;0.46', 764451999), dr(116582451, 913094398,
        1191555328, 913094397, 845104083, 116582448, 1367268107, 1367163356, 13872897, 13872895, 1157304436, 1157304437, 144013670,
        135309587, 844844724, 844844718, 912411405, 116582457, 116582465, 140785832, 844844728, 845111129, 1293302419, 1293302420,
        1293302421), stp('-1;0', [1313973620, 1313973617]), stp('0;0.54', [1313973617, 6974064680]),
    fw([3221154746, 1313973571], [3221154746, 1423005253], [3221154745, 6440875969]),
    extent_cut=[[-25, 55, 138, 128], [25, 0, 138, 55], [70, -65, 138, 0], [-126, -132, -25, -20], [-126, -20, -80, 15]],
    spots=[(-70.3, 37.4, -0.8), (-85.5, 45.8, -1.8), (-104.4, 57.9, -3.0), (-73.6, 25.5, -1.0), (-95.4, 41.6, -2.4), (-115.5, 54.1, -3.7)],
    ground=[[-56.4, 26.1, 0], [-54.1, 9.1, 0], [-21.9, -5.1, 0]],
    stop_names=[[-1.5, -12.2, 'Seuzach, Bahnhof (bus bay)', 'bus'], [-67.6, 33.2, 'Seuzach, Bahnhof (Stationsstrasse)', 'bus']])
S('sierre', 'Sierre/Siders', (7.53282, 46.29201), (46.288, 7.5245, 46.2965, 7.5415), (-195, -122, 208, 115),
    ['8501509', '8579409', '8501996', '8594615'],
    {-1: (-4.4, 'Underpasses'), 0: (0.0, 'Platforms, Place de la Gare & Gare Routière'), 1: (7.0, 'West Overpass (Passerelle)')},
    [('Place de la Gare (station building)', -31, 13), ('Gare Routière (south bus hub)', -34, -70),
     ('Hôtel de Ville / Place de la Gare North', -51, 83), ('Rue de la Monderèche (west overpass)', -71, -112),
     ('East underpass (north stairs)', 45, 54), ('East underpass (south exit)', 79, -11, -1),
     ('Main underpass (southeast exit)', 32, -59, -1)],
    nds(('bus-plg', -59.5, -3.3), ('c_p23_portal', -6.8, -8.3), ('gr_st', -2.5, -56.4), ('gr_ab', -57.0, -80.5), ('gr_cd', -34.0, -70.5),
        ('gr_efg', -16.0, -63.0), ('gr_gh', 3.5, -53.5)), wlw(0, 148258953, uic='8501509'),
    rt(8905773, level=0, uic='8501509', wheelchair='yes'),
    wlw(0, 722719728, area='yes', building=None, covered='yes', highway='pedestrian', layer=None),
    wlw(0, 1199134432, 1199134433, bus='yes', highway='platform', local_ref='A', railway=None, ref='A', uic='8594615'),
    nt(11115942028, wheelchair='yes'), wlw(0, 224920345, covered='yes', layer=None, tunnel=None), wd('0;-1', 639086161),
    wuw('-1;0', 639086163), wlw(-1, 639086162, 1311503497, 1070437055, 1022271171, 224544141, 58505224),
    wu('-1;0', 357520992, 224544142, 357520990), nt(12139840544, level='-1;0', wheelchair='yes'),
    wlw(1, 719912041, 642654468, 642654469, 1012472979), nt(6049522640, 6049522641, 6774472603, level='0;1', wheelchair='yes'),
    wu('0;1', 639086165, 1261409307), wd('1;0', 639086167, layer=None), wd('1;0', 722208899), w0(1260593885, 913662240, 1034127529,
        1034127531, 1034127532, 1014626955, 180470724, 1014626952, 1014626953, 1014626951, 1014626958, 1014626960, 100133204, 42379501,
        49265136, 1203474191, 1435266406, 58505475, 1014626942, 1014626941, 642217470, 1022210523, 1022271170, 1022271169), dr(357520991,
        1311503498, 1022271172, 1022271173, 1262070592, 722208898, 1311503499, 1012472975, 1012472978, 1435525659, 1435525660, 1022271174,
        1541414880, 1541414881, 1541414882, 1541414884, 1541414878, 1541414876, 180470725, 244420433, 441921499, 441921500, 441921501,
        244301937, 1009971083, 1009971084, 1020284124, 1020284125, 1020284126, 1014626938, 119059343, 119059356, 1014626940, 1014626943,
        1014626950, 1022210522, 1022271176, 1022271177, 1022271178, 499842045, 1014626939),
    fw([9360884863, [-57.2, 78.5], [-60.7, 83.2]], ['bus-plg', 9526790559], [6757044752, 6774472603]),
    wy([[-55.5, -1.3], 'bus-plg', [-63.5, -5.3]], bus='yes', highway='platform', level=0, local_ref='A',
        name='Sierre/Siders,Place de la gare', pt='platform', ref='A', uic='8579409'), ft(0, [6022457674, 2792935963],
        [6774472603, 'gr_ab', 6774472602, 'gr_cd', 'gr_efg', 'gr_st', 12139840543, 12139840544, 'gr_gh'], covered='yes'),
    tn('-1;-0.69', [3627462045, 'c_p23_portal'], covered='yes', incline='up'), fu('-0.69;0', ['c_p23_portal', 3627462046], covered='yes'),
    wy(['gr_st', 12139840541], highway='steps', incline='down', level='0;-1'), wy([[-62.0, -87.0], [-57.9, -87.3], 6779339157, 'gr_ab'],
        bus='yes', highway='platform', level=0, local_ref='A', name='Sierre/Siders, gare routière', pt='platform', ref='A', uic='8501996'),
    wy([[-70.5, -80.0], [-69.5, -79.6], 6779339151, 'gr_ab'], bus='yes', highway='platform', level=0, local_ref='B',
        name='Sierre/Siders, gare routière', pt='platform', ref='B', uic='8501996'),
    wy([[-35.0, -76.5], [-31.0, -75.2], 6779339156, 'gr_cd'], bus='yes', highway='platform', level=0, local_ref='C',
        name='Sierre/Siders, gare routière', pt='platform', ref='C', uic='8501996'),
    wy([[-48.0, -69.0], [-47.2, -68.5], 6779339152, 'gr_cd'], bus='yes', highway='platform', level=0, local_ref='D',
        name='Sierre/Siders, gare routière', pt='platform', ref='D', uic='8501996'),
    wy([[-15.5, -67.0], [-12.6, -66.3], 6779339155, 'gr_efg'], bus='yes', highway='platform', level=0, local_ref='E',
        name='Sierre/Siders, gare routière', pt='platform', ref='E', uic='8501996'),
    wy([[-30.5, -60.0], [-29.5, -59.7], 6779339153, 'gr_efg'], bus='yes', highway='platform', level=0, local_ref='F',
        name='Sierre/Siders, gare routière', pt='platform', ref='F', uic='8501996'),
    wy([[-20.0, -70.5], [-17.2, -69.6], 'gr_efg', 6779339150, 'gr_gh'], bus='yes', highway='platform', level=0, local_ref='G',
        name='Sierre/Siders, gare routière', pt='platform', ref='G', uic='8501996'), wy([[-1.0, -46.0], [1.3, -45.3], 6779339154, 'gr_gh'],
        bus='yes', highway='platform', level=0, local_ref='H', name='Sierre/Siders, gare routière', pt='platform', ref='H', uic='8501996'),
    modes_from_osm=True, extent_cut=[[-195, 25, -82, 115], [60, -122, 208, -22], [-20, 96, 105, 115], [15, -122, 60, -76]],
    area_names=[(-14, -20, -1, 'Main underpass'), (62, 22, -1, 'East underpass'), (-30, -68, 0, 'Gare Routière'),
        (-85, -60, 1, 'West overpass (Passerelle)')])
S('sihlau', 'Sihlau', (8.52516, 47.30328), (47.2988, 8.5187, 47.3078, 8.5317), (-60, -68, 66, 78),
    ['8503099', '8511413'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Sihlaustrasse (south-west)', -17.2, 17.8, -0.14), ('Sihlaustrasse (north-west)', -53.3, 56.6, -0.14),
     ('Sihlaustrasse (south-east)', 60.8, -59.8, -0.14), ('Sihlstrasse / Bus stop (north-east)', 4.7, 19.1),
     ('Sihl riverbank (north-east underpass)', 17.3, 71.5, -0.86)],
    nds(('bus_sihlau', 18.1, 5.0)), wl('-0.14', 1217130448, 1217130438, 531932888, 1433095311),
    wu('-0.14;0', 1217130445, 110954709, 110954715), wl(0, 1217130443), wu('-1;-0.81', 33523689), wl('-0.81', 1217130449),
    wu('-0.81;-0.58', 38504236), wl('-0.58', 1433095315), wu('-0.58;-0.39', 1433095314), wl('-0.39', 1433095313),
    wu('-0.39;-0.14', 1433095312), wl(-1, 1433095322), wu('-1;-0.86', 1433095321), wl('-0.86', 1433095320), wu('-0.86;-0.64', 1433095319),
    wl('-0.64', 1433095318), wu('-0.64;-0.44', 1433095317), wl('-0.44', 1433095316), wu('-0.44;0', 878964184), wd('0;-0.86', 28729546),
    wl('-0.86', 1217130447, name='Sihlausteg'), dr(33523690, 1433095310, 1217130451, 878964185, 5053164, 516834600, 28729547, 36786161,
        109887730, 448850253, 963198269, 1194021728, 1433095309), fw([1265111163, 11277721096, 1265111149, 1265111177, 1265111196]),
    wy([1265111205, 11083729854, 382373227], highway='residential', level='-0.14', name='Sihlaustrasse'),
    ft(0, [13171674874, 13171674879, 13171674866, 'bus_sihlau', 13171674875], [11277601162, 8176940652, 13171674874], name='Sihlstrasse'),
    fd('-0.86;-1', [315878492, 8176940653]), ft(-1, [8176940653, 8176940654]),
    layers=LAYERS_3, area_names=[(-20, 33, -1, 'Underpass')])
S('sion', 'Sion', (7.35867, 46.2272), (46.223, 7.351, 46.2315, 7.367), (-208, -148, 242, 120),
    ['8501506', '8501994', '8583270', '8511475', '8506243'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms & Place de la Gare')},
    [('Place de la Gare (main hall)', 28, 29), ('Place de la Gare (PostAuto)', -13, 55), ('Avenue de France (Bus Sédunois)', -22, 87),
     ("Gare Sud (Rue de l'Industrie)", 32, -34), ('Rue de la Blancherie (west)', -92, 27)],
    nds(('p1_bl_w', -82.4, -8.4), ('p1_bl_e', -72.4, -5.5)), rt(7842869, level=0, uic='8501506'),
    wl(0, 1133895244, 980958750, 642215986, 885196746), nt(12157691825, level='-1;0', wheelchair='yes'), wd('0;-1', 937260170),
    wl(0, 321121438, incline=None), wt(282342607, 282342608, wheelchair='yes'),
    wl(-1, 245089378, 245089380, 937260161, 937260174, incline=None),
    wl(-1, 937260171, 937260176, 282343540, 937260172, 1557252948, 1557252949, 1557252950, 1557252951, 317586065, 317586066),
    wu('-1;0', 274506705, step_count=None), wuw('-1;0', 704450293, 937260175), wuw('-1;-0.64', 317586068),
    wl('-0.64', 1444117310, 1557252952, 317696842, 322505563, 322505564, 322505565, 1133895242), wt(321121440, sidewalk='separate'),
    wdw('-0.35;-0.64', 317586070), wdw('0;-0.35', 317586069), wuw('-0.64;0', 317696843, 322505562), wdw('0;-0.64', 1444117309),
    nt(8681221713, 8681221715, highway=None), wl(0, 937270202, 937270203, 937270204, 976970887, 1112502118, layer=None), dr(236858112,
        1364007208, 363748044, 224264606, 1133895243, 874637078, 874637080, 874637081, 936922517, 936922524, 936922527, 936922528,
        936922529, 936922530, 936922531, 936922532, 936922533, 936926447, 274506690, 274506691, 274506693, 274506694, 274506695, 274506696,
        274506697, 274506698, 274506700, 274506701, 274506703, 274506704, 474649221, 687841369, 738571759, 984801367, 984801368, 1016872346,
        1016872347),
    wy([2448219236, 2862624043, 2862624050, 2862624052, 'p1_bl_w', 'p1_bl_e', 2523374445, 8684201275, 2862624056, 2862668751, 8788373372,
         4191717940, 8788373378, 8788373379, 8788373377, 2862624059, 8684360214, 2862668755, 2862624058, 2862624061, 2448219229, 8788373375,
         6870847069, 8788373374, 2448219235, 2656241552, 2448219236],
        area='yes', level=0, pt='platform', railway='platform', ref='1', shelter='yes', uic='8501506'), fw([12630184924, 12157691825],
        [10178307060, 8684423452, 3238701813, 3238701812, 3238701836], [9032222856, 2330834320], [3208607875, [-21.8, 86.2]]),
    tn(-1, [12157691825, 8684279991]),
    fu('-1;0', [3238701818, 3238701817, 3238701816, 3238701815, 3238701833, 10178307060], [3786393553, 9032222856]), ft(0,
        [12965950583, 12964421851, 12964410295, 12964410296, 12964410297, 12964410298, 12964410299, 12964410300, 12964450502, 12964450503,
         12964450504, 3208607875, 3249145203],
        covered='yes', name='Sion, poste/gare'),
    extent_cut=[[150, -148, 242, -10], [15, 88, 242, 120], [-208, 60, -105, 120], [-208, -148, -95, -55], [135, -148, 242, -88]],
    area_names=[(33, 0, -1, 'Main underpass'), (0, 52, 0, 'Place de la Gare')])
S('sissach', 'Sissach', (7.81216, 47.46257), (47.4585, 7.8055, 47.4665, 7.819), (-188, -64, 134, 88),
    ['8500026', '8578259'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms & Bus Terminal')},
    [('Bahnhofstrasse (Station building & underpass)', -25.4, 39.3), ('Bahnhofplatz (Bus terminal A-G)', 43.5, 4.6),
     ('Bahnhofstrasse West (Platform 1)', -49.3, 30.9), ('Felsenstrasse (South underpass & Bus H)', -54.4, -23.9)],
    nds(('bus-g-w', 45.0, -2.5), ('bus-g-e', 65.0, -8.5), ('ne-ramp-bot', -25.0, 24.9), ('ne-ramp-top', 15.8, 10.0),
        ('felsen-bus-h', -78.5, -22.5)), wlw(0, 181098464, uic='8500026'), rt(15552301, level=0, uic='8500026', wheelchair='yes'),
    wlw(0, 843818830, 843818829, 843818827, 843818819, 843818828, 1058207583, uic='8578259'), wlw(-1, 32701155, 637151002, 1144042813),
    wd('0;-0.5', 1058207571), wd('-0.5;-1', 637151003), w0(1058207572, 31714506, 32701153, 32701154, 699451493, 1058207568, 1132752950,
        1144042810, 1149178123, 1149178124, 1149855314, 1149855315, 1149855316, 1315662835, 1424119194, 1424119195, 1424119196, 1424119197,
        1424119199, 1424119200, 1424119201, 154336845, 48775355), wd('0;-1', 637150999), wu('-0.5;0', 637151001),
    dr(1144042812, 637151000, 224174653), wy(['bus-g-w', 'bus-g-e'], bus='yes', highway='platform', level=0, local_ref='G',
        name='Sissach Bahnhof', pt='platform', ref='G', uic='8578259'), fw([13116140201, 'bus-g-w'], ['bus-g-e', 13116140202],
        [7871444576, 13089131833], ['ne-ramp-top', 10562159255], [13089131842, 13089131845]),
    ft(0, [6046571277, 354838251, 6568169446, 294931410], name='Bahnhofstrasse'), tn(-1, [6007157282, 'ne-ramp-bot'], layer=-1),
    fu('-1;0', ['ne-ramp-bot', 'ne-ramp-top'], covered='yes'), fu('-1;-0.5', [6007157276, 6007157277], covered='yes'),
    ft('-0.5', [6007157277, 6007157279, 6007157278], covered='yes'), fu('-0.5;0', [6007157278, 13089131842], covered='yes'),
    wy([247636043, 247636044, 6568174559, 'felsen-bus-h', 367958642], highway='residential', level=0, name='Felsenstrasse',
        sidewalk='right'),
    extent_cut=[[-188, -64, -115, -12], [-115, -64, -82, -34], [62, 34, 134, 88], [-42, 62, 134, 88]],
    area_names=[(-33.5, 15.5, -1, 'Underpass')])
S('solothurn', 'Solothurn', (7.54395, 47.20406), (47.1995, 7.536, 47.2085, 7.5525), (-255, -138, 215, 125),
    ['8500207', '8572373', '8510916', '8505439'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz / Dornacherplatz', -75, 36), ('Hauptbahnhofstrasse (NW ramp)', -180, 64), ('Dornacherplatz Nord (north ramp)', -84, 81),
     ('Bahnhofstrasse (SW ramp)', -146, 17), ('Holunderweg (south exit)', -21, -77)],
    nds(('bus-z', -107.6, -96.2), ('bus-b-s', -113.5, 36.5)), nt(9237427480, 9237779781, level='-1;0', wheelchair='yes'),
    wl(-1, 303301619, 303301620, 156467126, 148116568), wl('-0.46;0', 120222517), wl(-1, 1000790343, 1000787608, incline=None),
    wl('-1;0', 251197201), wl('0;-1', 1134005174), wu('-1;-0.56', 338172524), wuw('-0.56;0', 156467125), wl('-0.71', 148116554),
    wuw('-0.71;0', 156467127), wuw('-0.59;0', 156467124), dr(1289681485, 123695460, 1000790344, 156430666, 1000790345, 156467122, 49588511),
    fu('-1;-0.46', [1348472141, 11958660473, 7015374366, 1348472130]), ft('-0.46', [1348472130, 4266855189]),
    fu('-0.46;0', [4266855189, 4266855190]), tn('-1;0', [1427533234, [-34.6, 3.0], 1427533236], incline='up'),
    stp('-1;0', [1427533234, [-47.8, 0.3], 1687169263], step_count='25'), tn(-1, [409454832, 1687169299], layer=-1),
    tn('-1;-0.71', [1687169299, 510825243], incline='up', layer=-1),
    tn('-0.71;-0.59', [510825243, 630642493, 1687169301], incline='up', layer=-1),
    ft(0, [4317411568, 6522700681, 'bus-z'], name='Zuchwilerstrasse'),
    ft(0, [1149004603, 'bus-b-s', 1687169291, 13203317698, 13901551092, 9239959551], name='Bahnhofplatz'),
    fw([9238945282, 1148870092, 11944956143]),
    area_names=[(-45, -15, -1, 'Main underpass'), (-110, 45, -1, 'Dornacherplatz underpass')])
S('sood-oberleimbach', 'Sood-Oberleimbach', (8.52152, 47.31962), (47.3151, 8.515, 47.3241, 8.528), (-95, -56, 26, 118),
    ['8503095', '8511412'], {0: (0.0, 'Street level'), 1: (6.7, 'Footbridge')},
    [('Soodstrasse (east forecourt)', 11.8, 49.9), ('Soodstrasse (south building passage)', 19.2, 40.6),
     ('Soodstrasse (south platform end)', 7.4, -50.7), ('West forecourt (footbridge tower)', -16.4, 47.1),
     ('Bürgliweg (west footbridge)', -91.1, 72.7, 0.7)],
    nt(7904829542, 10784750701, level='0;1'),
    wl(0, 860839682, 860839681, 136134945, 136134944, 1159705239, 1159705236, 858123608, 858616465, 1159705252, 1159705243, 1159705246),
    wu('0;0.5', 1159705254), wu('0.5;1', 1159705250), wu('0;0.25', 1159705253), wl('0.25', 1159705257), wu('0.25;0.5', 1159705233),
    wl('0.5', 1159705249), wu('0.5;0.75', 630935804), wl('0.75', 1159705240), wu('0.75;1', 1159705242),
    wl(1, 1159736952, 1159705234, 1159705245), wu('0.70;1', 1217525665), wl('0.70', 10589817, name='Bürgliweg'), dr(858616459, 963431195,
        1159705256, 1064288720, 1159705235, 1159705258, 1159705247, 1159705244, 26233435, 35962434, 35962438, 36392329, 110929787,
        136134422, 136134423, 354174494, 504628722, 604628407, 604628408, 604628409, 604628850, 858616463, 858616464, 859673992, 930557156,
        1159705255, 1159705260, 1161108645, 1191834542, 1191834546, 1191834547, 1191834548, 1191834549, 1191834550, 1191834552, 1191834553,
        1226247448, 1370389607, 1370389608),
    fw([1265011518, 1265011531, 12012410581, 12012410579, 12012410582, 1265011502, 12012410583, 12012410578, 12012410584, 1265011540,
         12012410585, 8023279901, 1998270277, 1493772779, 1265011506],
        [12012410580, 1265011518], [8004095808, 3599348689, 3599348686, 3599348682, 5957115986]), ft(0, [8004095795, 1493772783],
        [8004095800, 8004095801, 8004095802, 8004095803, 8004095804, 8004095805, 8004095806, 8004095807, 8004095808], name='Soodstrasse'),
    level_height=6.7, layers=LAYERS_3, extent_cut=[[-95, -56, -25, 35]], area_names=[(-10, 47, 1, 'Footbridge')])
S('spiez', 'Spiez', (7.67962, 46.68651), (46.6815, 7.672, 46.6915, 7.688), (-198, -176, 160, 198),
    ['8507483', '8576333'],
    {-1: (-4.5, 'Main underpass & lower plaza'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus'), 1: (6.1, 'South footbridge'),
     2: (10.8, 'Obere Bahnhofstrasse South')},
    [('Bahnhofplatz (station building)', 35, 15), ('Bus terminal (Bays A–D)', 72, -30), ('Bahnhofstrasse (lower plaza / P+R)', 7, 80, -1),
     ('Seestrasse (underpass north-east)', 47, 44, -1.6), ('Obere Bahnhofstrasse (west underpass)', -42, -31, 0.72),
     ('Obere Bahnhofstrasse (south footbridge)', 50, -138, 2), ('Bahnhofstrasse South (footbridge)', 120, -76)],
    nds(('bp-n1', -0.7, 87.1), ('bp-n2', 6.8, 78.3), ('bp-n3', 19.8, 63.5), ('bp-n4', 41.1, 38.7), ('bp-w1', 3.4, 75.2),
        ('lp-w1', -0.7, 87.1), ('lp-w2', -0.3, 87.4), ('lp-w3', 0.8, 88.6), ('lp-w4', -4.4, 93.8), ('lp-w5', -4.7, 93.5),
        ('lp-w6', -15.8, 104.6), ('lp-w7', -17.5, 102.9), ('lp-w8', -18.0, 102.4)), wlw(0, 99034974, uic='8507483'),
    rt(9068328, 9068329, level=0, uic='8507483', wheelchair='yes'), wlw(-1, 482893023, 426059863, 482889143), wlw(-1, 482889144, layer=-1),
    wl('0;-1', 482794059, 482794060, 32523352, 32795546), wlw('-1;0', 337527514, 337527515, 482893024),
    wl('-0.20', 482809642, 1419422478, 1419422479, 1419422480, 1553023959), wd('0;-0.20', 482809638, 482809639),
    wd('-0.20;-1', 482809637, 482889145), wl(0, 1553023960, 1357547055, 1072700558, 1072700556, 702301824), wl(-1, 1419422477, 1419422481),
    wl('-1.60;-1', 651573028), wl('-1.60', 651573029, 482794681), wl('0.72', 791083773), wl(1, 32795706),
    wd('1;0.58', 482896767, 482896765, 482896762), wl('0.58', 32795866, 482896763, 482896760),
    wd('0.58;0', 482896766, 482896764, 482896761), wu('1;1.5', 482896755, 482896757), wl('1.5', 482896759, 482896758),
    wu('1.5;2', 482896754, 482896756), wl(2, 702301825, 702301826), wl(0, 670720058, 670720059, 1357547054, uic='8576333'), dr(482812968,
        482809640, 482809636, 331868367, 482794061, 482897078, 482897080, 702301827, 331868368, 1579786686, 1553023963, 1553023958,
        32913985, 24250869, 215393929, 1553023955, 1553023956, 32522691, 1553023957, 1357547057, 146589130, 146589133, 173883832, 32795647,
        330565288, 330565545, 32913214), ft(-1, [4756673151, 4756673152], [13043335351, 13043335339, 13043335340, 13043335347]),
    wy([4756042089, 4756042090, 4756042091, 9841695849, 4756707868, 'bp-w1', 9841695850, 4756001755, 'bp-n1', 'bp-n2', 'bp-n3', 4756001777,
         'bp-n4', 4756001775, 4756042089],
        area='yes', highway='pedestrian', level=0),
    wy([4756001747, 13043335345, 4756013714, 4756013713, 4756013712, 4756013711, 4756013710, 4756013709, 13043335346, 4756013708,
         4756013707, 4756001763, 4756001769, 4756001770, 4756673146, 'lp-w1', 'lp-w2', 'lp-w3', 'lp-w4', 'lp-w5', 'lp-w6', 'lp-w7', 'lp-w8',
         4756001744, 4756001745, 4756001746, 4756001747],
        area='yes', highway='pedestrian', layer=-1, level=-1, name='Lower Bahnhofplatz'),
    fd('0;-1', [9841695836, 370669011, 12527881711, 12527881712, 13043335338, 13043335345, 13043335351]),
    tn(-1, [6109745017, 4755869426, 4755869428, 365740248, 369565546, 4755869432], layer=-1),
    stp('-1;0', [4755869432, 7395485650, 7395485651, 4755869430], covered='yes'), ft(0, [4755869430, 4756740546], covered='yes'),
    stp('0;0.72', [4756740546, 7395485652, 7395485653, 4756740547], covered='yes'),
    ft('0.72', [4756740547, 7395471377, 7395471379], covered='yes'),
    wy([7395471380, 365738593, 7395485734, 7395485698, 4796293412, 7395485681, 3379257680, 3445400520], highway='residential', incline='up',
        level='0.72;2', name='Obere Bahnhofstrasse'), ft(0, [9841467741, 9841467742], covered='yes', indoor='yes'),
    fw([9841695847, [46.6, 18.1], 9841467741], [4755869427, 9841467741], [12563346275, 14129603280],
        [983973699, 6281019870, [73.3, -37.1], 1119318713, 4221743955, 14129603282]), wy([12563346276, [63.5, -39.0], 983973699], bus='yes',
        highway='platform', level=0, name='Spiez Bahnhof', pt='platform', ref='A', shelter='yes', uic='8576333'),
    modes_from_osm=True,
    extent_cut=[[55, 42, 160, 198], [105, -25, 160, 42], [130, -85, 160, -25], [-25, 130, 55, 198], [-80, 168, -25, 198],
        [-198, -176, -55, -35], [-55, -176, 35, -135], [-198, -35, -90, 55]],
    area_names=[(8, 10, -1, 'Main underpass')])
S('st-gallen', 'St. Gallen', (9.36878, 47.42283), (47.418, 9.361, 47.4275, 9.377), (-135, -165, 225, 195),
    ['8506302', '8574095'], {-1: (-3.6, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (station hall)', 68, 22), ('Bahnhofplatz (Rathausunterführung)', 111, 70), ('Bahnhofplatz (West underpass)', 5, -43),
     ('Kornhausstrasse (Rathausunterführung north)', 43, 134), ('OST Campus / Rosenbergstrasse (West underpass north)', -65, 25),
     ('Lagerstrasse (West underpass ramp)', -104, -39)],
    wl(0, 1070827027, 1070827028, 1149747330, 1122127558, 1123077421), wl('-0.5;0', 378097954, 1225613051), wl('-1;-0.5', 1225613050),
    wl(-1, 685083633, 1308754468, 1308754469, 1308754470, 1308754471, 1308754472, 1308754473), wt(1122127557, incline='up'),
    nt(3807990395, level='-1;0'), dr(377429477, 377429478, 378097968, 378097970, 587471788, 587471789, 377429479, 443271783, 1523995547,
        1524301868, 1559827121, 1334546647, 1343870774, 1555990039, 1344583961, 1344583962, 1344583963), fw([11365887710, 13460142599]),
    modes_from_osm=True,
    extent_cut=[[-135, -13, -68, 18], [-135, 18, -69, 32], [-135, 32, -80, 52], [60, -165, 225, -15], [-135, 76, -15, 195],
        [-15, 155, 40, 195]],
    area_names=[(75, 92, -1, 'Rathausunterführung'), (-35, -10, -1, 'West underpass')])
S('st-gallen-st-fiden', 'St. Gallen St. Fiden', (9.39283, 47.434537), (47.4305, 9.3855, 47.4385, 9.4005), (-138, -92, 92, 146),
    ['8506303', '8594351', '8589555'],
    {-1: (-3.7, 'Underpass'), 0: (0.0, 'Platforms & Bachstrasse'), 1: (9.0, 'Passerellenweg & Bhf. Süd')},
    [('Untere Lindentalstrasse (station building)', 34.2, -19.0), ('Untere Lindentalstrasse (Passerellenweg lift)', -50.5, -53.6),
     ('Lindentalstrasse (Passerellenweg / Bhf. Süd)', -42.9, -75.8, 1), ('Bachstrasse (Passerellenweg north ramp)', -98.2, 77.9),
     ('Areal Bach (Passerellenweg north stairs)', -93.9, 8.2)],
    nds(('p34-ramp-portal', 1.43, 5.98), ('p34-stairs-bot', -7.88, 1.76), ('p1-ramp-portal', 10.85, -15.28),
        ('p1-stairs-bot', 1.74, -19.48), ('bhf-sued-e-w', 68.0, -36.0), ('bhf-sued-e-m', 73.0, -33.6), ('bhf-sued-e-e', 78.0, -31.0),
        ('bhf-sued-w-n', 48.0, -64.5), ('bhf-sued-w-s', 53.0, -75.5), ('bach-a-w', -4.0, 103.2), ('bach-a-e', 5.0, 106.6),
        ('bach-b-w', -50.5, 96.4), ('bach-b-e', -40.5, 100.3), ('bach-c-e', -20.3, 131.4), ('bach-c-w', -27.5, 135.7),
        ('bach-d-e', -11.5, 136.0), ('bach-d-w', -20.0, 141.0)), wlw(0, 99315753, 99315759, uic='8506303'),
    wlw(-1, 99354816, 1452294031, 1452294032), w0(1130882829, 1131823399, 1380032052, 997515062, 1307756538, 1311974606, 997639829,
        997639832, 997639834, 997639828, 1524704295, 24955832, 99056957, 99315754, 377126278, 377126280, 480275865, 480275870, 1380032045,
        997515053, 1130882831, 1131823392, 1131823393, 1131823394, 1131823395), wu('0;0.5', 99315755, 1380032047),
    wl('0.5', 480275873, 1380032048), wu('0.5;1', 480275872, 1380032049), wd('1;0', 480275871),
    nt(10553254115, 12776536142, level='0;1', wheelchair='yes'), wlw(1, 1131823398, name='Passerellenweg'),
    wt(41844171, 1246117190, 378103033, 1380032050, name='Passerellenweg'), wl(0, 1380032053), wdw('1;0.74', 41844136),
    wuw('0;0.74', 24424183), wlw(1, 1320068846, name='Lindentalstrasse'), wlw(1, 1320068826, name='Werkstrasse'), wlw(1, 8093119),
    wu('0;0.16', 1524704293), wlw('0.16', 1524704294, 1347511180), wuw('0;0.08', 1320630907), wuw('0.08;0.16', 1320630908), dr(99350685,
        480275866, 1380032046, 1130882830, 1320630909, 1320630910, 1320630914, 24684850, 25403093, 997639831, 1243461271, 1475942138,
        1475942139, 1354615751, 1131823396, 1524704299, 24321343, 25349848, 46898517, 24684626, 225395166, 225395168, 997515069, 55894495,
        1347511181, 1347511184, 1347511188, 1347511178, 1347511179, 984467261, 997515060),
    fd('0;-0.75', [1149169008, 'p34-ramp-portal'], [10926268150, 'p1-ramp-portal']),
    tn('-0.75;-1', ['p34-ramp-portal', 13318849287], ['p1-ramp-portal', 13318849285], incline='down', indoor='yes'),
    tn(-1, [13318849286, 'p34-stairs-bot'], [13318849284, 'p1-stairs-bot'], indoor='yes', layer=-1),
    stp('-1;0', ['p34-stairs-bot', 4732771552], ['p1-stairs-bot', 10539091478]),
    fw([3804902620, [10.0, 12.8], [1.0, 8.8], [-8.5, 4.6], 4732771552], [1148931370, [12.0, 7.2], [2.0, 2.8], [-7.0, -1.2], 4732771552],
        [9211558671, 'bach-a-w'], ['bach-a-e', 9211558667], [12110506970, 'bach-b-w'], ['bach-b-e', 9211558663]), ft(1,
        [12146267477, 13538428568], [12146267477, 9823946061, 1145899160, 60633877, 'bhf-sued-e-w'], [60633877, 12215859930],
        name='Lindentalstrasse'), wy(['bhf-sued-e-w', 'bhf-sued-e-m', 'bhf-sued-e-e'],
        [12215859934, 'bhf-sued-w-n', 'bhf-sued-w-s', 13538428564], bus='yes', highway='platform', level=1,
        name='St. Gallen St. Fiden, Bhf. Süd', pt='platform', uic='8594351'),
    fu('0;0.16', [9211558660, 12221452197, 12221452198, 12464774790]), ft('0.16', [12464774790, 12221452199, 12221452200],
        [12221452200, 13897105698, [-27.5, 135.7]], [12221452195, 12464774789, [-20.0, 141.0]], [13897105698, 'bach-c-e'],
        [12464774789, 'bach-d-e']), wy(['bach-a-w', [0.8, 105.0], 'bach-a-e'], bus='yes', highway='platform', level=0,
        name='St. Gallen, Bachstrasse', pt='platform', ref='A', uic='8589555'), wy(['bach-b-w', [-46.7, 98.6], 'bach-b-e'], bus='yes',
        highway='platform', level=0, name='St. Gallen, Bachstrasse', pt='platform', ref='B', uic='8589555'),
    wy(['bach-c-e', [-22.7, 133.0], 'bach-c-w'], bus='yes', highway='platform', level='0.16', name='St. Gallen, Bachstrasse', pt='platform',
        ref='C', uic='8589555'), wy(['bach-d-e', [-15.1, 137.7], 'bach-d-w'], bus='yes', highway='platform', level='0.16',
        name='St. Gallen, Bachstrasse', pt='platform', ref='D', uic='8589555'),
    level_height=4.5, extent_cut=[[-138, 122, -52, 146], [32, 48, 92, 146], [-138, -92, -62, -64], [68, -92, 92, -45]],
    area_names=[(0, -8, -1, 'Underpass'), (-66, -22, 1, 'Passerellenweg')])
S('st-margrethen', 'St. Margrethen SG', (9.63914, 47.45318), (47.448, 9.63, 47.4585, 9.6485), (-205, -75, 245, 158),
    ['8506314', '8574111'], {-1: (-4.7, 'West underpass'), 0: (0.0, 'Platforms & Bahnhofplatz'), 1: (6.8, 'Passerelle Altfeld')},
    [('Bahnhofplatz (station building & West underpass)', -116.5, 19.7), ('Bus Terminal St. Margrethen SG, Bahnhof (A/B)', -154.0, 17.7),
     ('Bahnhofplatz East (Passerelle Altfeld South)', -21.9, -23.0), ('Altfeld / Stadler (Passerelle North stairs)', 32.2, 69.5),
     ('Altfeld / Grenzstrasse (Passerelle North ramp)', 48.8, 148.8)],
    nds(('wup-stair-foot', -136.2, 43.9), ('wup-ramp-portal', -115.0, 37.8)),
    rt(11214997, 10201138, level=0, uic='8506314', wheelchair='yes'), wlw(0, 881064539, bus='yes', ref='A;B', uic='8574111'),
    wu('-1;0', 497038450), wuw('-1;0', 901367681), w0(901367680, 642200597, 817256078, 817256080, 899190928, 899190929, 929146331,
        902635623, 229936927, 229936929, 229936932, 229936935, 143047031, 122064955, 229972542, 261953110), wlw(0, 497038454, incline=None),
    wlw(1, 899190933, 1454917488, 899190927, highway='footway'), wuw('0;1', 899190926, highway='footway'),
    wu('0;1', 899190930, 899190931, 902635625), nt(8617047588, 8383645673, level='0;1', wheelchair='yes'),
    wlw(0, 902635621, 902635622, layer=None), wuw('0;0.61', 902635624, highway='footway'), wuw('0.61;1', 902635620),
    wlw(0, 28272927, 903190182, highway='footway'), dr(497038453, 897722484, 897722485, 497038452, 817256079, 929146332, 229972543,
        229936934, 1312035956, 882472745, 35197353, 35565683, 25463127, 242263139, 258485348, 899190932, 899190935, 903190180, 1003971294,
        1241319757, 1241319758, 1241319759, 1241319760, 1241319761, 1241319762, 1312005389, 1312006372, 1312034041, 1312034042, 1312034043,
        1312034044, 1312034045, 1312034046, 1312036330, 1384060194, 1456707467, 1456707468, 1457155052, 1457155053, 1536340188, 1536340190,
        1572409624, 1572478989, 229936925, 229936930, 897722486, 897722488),
    fw([[-139.47, 14.46], 11535030193], [[-168.13, 22.67], 4886725258], [[-140.05, 12.48], 2384727399]),
    tn(-1, [4886725257, 4886725256], indoor='yes', layer=-1), tn(-1, [4886725256, 'wup-stair-foot'], indoor='yes'),
    stp('-1;0', ['wup-stair-foot', 7632695311], step_count='28'),
    tn('-1;-0.63', [4886725256, 'wup-ramp-portal'], incline='up', indoor='yes'), fu('-0.63;0', ['wup-ramp-portal', 7632695314]),
    ft(1, [8354898046, 8617047588], bridge='yes', layer=1), ft(0, [8354898035, 8354898050], name='Altfeldstrasse'),
    modes_from_osm=True, extent_cut=[[-205, 65, 15, 158], [65, 65, 245, 158], [-205, -75, -130, -25], [118, -75, 245, -52]],
    area_names=[(-131.5, 33.4, -1, 'West underpass'), (8.0, 25.0, 1, 'Passerelle Altfeld')])
S('st-maurice', 'St-Maurice', (7.00173, 46.21616), (46.2107, 6.9937, 46.2217, 7.0097), (-35, -238, 86, 228),
    ['8501403', '8570650'], {-1: (-3.5, 'Underpass & Avenue de la Gare'), 0: (0.0, 'Platforms & Place de la Gare')},
    [('Place de la Gare (station building)', 41.7, 28.2), ('Place de la Gare (Bus St-Maurice VS, gare)', 46.5, 3.3),
     ('Avenue de la Gare (east underpass)', 65.1, 70.5, -1)],
    nds(('p23_st_bot', 3.94, 66.53), ('p23_rmp_bot', 3.54, 58.61), ('p46_rmp_bot', -12.4, 62.18), ('forecourt_s', 40.0, 2.0)),
    rt(12967737, level=0, ref='1', train='yes', uic='8501403', wheelchair='yes'),
    rt(12967869, level=0, ref='2;3', train='yes', uic='8501403', wheelchair='yes'),
    rt(12967870, level=0, ref='4;6', train='yes', uic='8501403', wheelchair='yes'), wlw(-1, 353390932),
    wlw(-1, 964505622, 964505623, incline=None, indoor='yes'), wu('-1;0', 285541799, 285541802),
    wlw('-0.71', 1259259910, 1259259911, 1259259909), w0(964502298, 1259259915, 1259259916), dr(285541804, 964516808, 285541800, 964516810,
        285541801, 285541803, 964502297, 1259259917, 217128039, 218414292, 353390931, 66455807, 80831702, 1259259918, 1259259929,
        1382478013, 1382478015, 1382478016, 1395413062, 80831699, 1259259913, 1259259914, 1259259912, 497699229, 217128043),
    tn(-1, [2892027632, 2892027633, 2892027634, 8921656520, 'p46_rmp_bot'], [2892027634, 'p23_st_bot'], indoor='yes', layer=-1),
    stp('-1;0', ['p23_st_bot', 2892027637]), tn('-1;-0.83', [2892027634, 'p23_rmp_bot'], incline='up', indoor='yes', layer=-1),
    fu('-0.83;0', ['p23_rmp_bot', 2892027630]), fu('-1;0', ['p46_rmp_bot', 2892027629]),
    fu('-1;-0.71', [8921520641, 8921520642, 8921520643, 8921520644, 8921520645, 8921520629]), fu('-0.71;0',
        [8921520629, 8921520646, 8921520647, 8921520648, 8921520651],
        [11707021363, 11707021362, 11707021361, 11707021360, 11707021359, 11707021358, 11707021357, 11707021354]),
    fw([8921520651, 8921520649, [26.5, 58.7]]),
    wy([942519265, 11707021352, 11707021353, 2264330567], highway='residential', level=0, name='Place de la Gare'),
    ft(0, [8921520638, [40.5, 15.0], 'forecourt_s', 11707021353], [[25.0, 2.0], 'forecourt_s'], name='Place de la Gare'),
    wy([11707021353, [51.6, 2.2], 983834923], bus='yes', highway='platform', level=0, name='St-Maurice VS, gare', pt='platform',
        uic='8570650'),
    credits=['© swisstopo', 'Mensuration officielle Canton du Valais / Amtliche Vermessung Kanton Wallis'],
    extent_cut=[[46, -238, 86, -28], [60, -28, 86, 24], [48, 92, 86, 228], [-35, -238, -22, -82], [-35, 86, -15, 228]],
    area_names=[(14.0, 63.5, -1, 'Underpass')])
S('st-moritz', 'St. Moritz', (9.846128, 46.497778), (46.4935, 9.839, 46.502, 9.8535), (-145, -75, 170, 170),
    ['8509253', '8574515'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Platforms / Plazza da la Staziun')},
    [('Plazza da la Staziun (station building)', -33.2, 27.9), ('Plazza da la Staziun (NE arcade)', -10.7, 53.6),
     ('Bus terminal (St. Moritz, Bahnhof)', -80.4, -32.2), ('Via Grevas / Lake St. Moritz', 74.5, -19.4, -1.35)],
    nds(('conc-1', -75.0, -36.5), ('conc-23', -66.5, -45.5), ('conc-67', -48.5, -61.5)), wl(0, 217009483, uic='8509253'),
    rt(13840264, 13840265, level=0, uic='8509253'), wl(0, 472155049, name='Bahnhofplatz'), wuw('-1.35;-1.25', 89058596),
    wlw('-1.35', 990655878), wuw('-1;0', 1034263031, 1034263032), wu('-1;0', 1034263034, 1034263033), w0(1071203303, 1071203304, 1071203305,
        1071203306, 1422107935, 1467908726, 966727279, 519913268, 990356205, 990356206, 990356207, 990843491, 990843493),
    wd('-1;0', 1071203300, 1071203307), wl(-1, 1071203301, 1071203308, tunnel='building_passage'),
    wlw(0, 268146932, 819940303, highway='pedestrian'), wlw(0, 519913257, 519913259, 519913261, 519913263, 519913265, 531892740, 894516575,
        894622277, 897620166, 1531235630, 1531761230, highway='footway'),
    dr(89058597, 1071203302, 89058598, 974540574, 916015461, 990843490, 990843492, 1240463110, 88727863, 723115598, 819940306),
    fw([9527902977, 'conc-1', 'conc-23', 'conc-67'], ['conc-1', [-71.5, -31.5]], ['conc-23', [-62.5, -42.0]], ['conc-67', [-44.5, -57.5]],
        [8418159014, 5068626631], [8418159013, 13955921121], [8418159013, 9151217534], [5068626635, 13955921125], [5068626634, 13955921124],
        [5068626633, 13955921123], [5068626632, 13955921122]), tn('-1.25;-1', [1033363298, 9527975520], incline='up', layer=-1),
    tn(-1, [9527975520, 9527975517, 9018982405, 9830481843, 1033363303], layer=-1), wy([[-70.5, -16.5], 8418159014, [-64.3, -11.4]],
        bus='yes', highway='platform', level=0, name='St. Moritz, Bahnhof', pt='platform', ref='A', uic='8574515'),
    wy([[-93.0, -35.3], 8418159013, [-86.9, -30.3]], bus='yes', highway='platform', level=0, name='St. Moritz, Bahnhof', pt='platform',
        ref='B', uic='8574515'), wy([[-96.0, -10.7], 5068626635, [-86.0, -11.8]], bus='yes', highway='platform', level=0,
        name='St. Moritz, Bahnhof', pt='platform', ref='C', uic='8574515'), wy([[-105.0, -17.8], 5068626634, [-95.0, -18.9]], bus='yes',
        highway='platform', level=0, name='St. Moritz, Bahnhof', pt='platform', ref='D', uic='8574515'),
    wy([[-113.5, -24.9], 5068626633, [-103.5, -26.0]], bus='yes', highway='platform', level=0, name='St. Moritz, Bahnhof', pt='platform',
        ref='E', uic='8574515'), wy([[-121.5, -32.2], 5068626632, [-111.5, -33.3]], bus='yes', highway='platform', level=0,
        name='St. Moritz, Bahnhof', pt='platform', ref='F', uic='8574515'),
    layers=None, area_names=[(25, 30, -1, 'Underpass'), (-64, -50, 0, 'Bahnhofplatz')])
S('stadelhofen', 'Zürich Stadelhofen', (8.5487, 47.36672), (47.3632, 8.5425, 47.3702, 8.555), (-140, -120, 120, 82),
    ['8503003', '8503059'], {-1: (-5.9, 'Stadelhofen Passage'), 0: (0.0, 'Street level'), 1: (8.2, 'Promenade')},
    [('Stadelhoferplatz (station building)', -27, -22), ('Stadelhoferpassage (Stadelhoferstrasse)', -90, 45),
     ('Schanzengasse (Promenade)', -31, 36, 1), ('Falkenweg (footbridge)', 9, -39)],
    wt(4394263, incline='up'), wt(88693700, step_count=None), wl(1, 1413032532, 1420176751, 1157465023), dr(1157465032),
    ft(1, [10764088692, 10764109015, 10764109014, 10764109017, 10764109013]), ft(None,
        [10764109013, 10764109012, 10764109016, 9706251692, 10764109011, 10764109009, 10764109010, 10764109008, 10764109033, 10764109032,
         10764109029, 10764109030, 10764109028, 10764109027, 10764109031, 10764109026, 10764109023, 10764109025, 10764109022, 10764109024,
         10764109021, 11063155753, 11063155750, 11063155751, 10764109020, 10764109019]),
    level_height=4.0, layers=LAYERS_3, credits=None, modes_from_osm=True, modes={'8503059': 'tram'},
    extent_cut=[[-20, 45, 120, 82], [22, -15, 120, 45], [65, -45, 120, -15]], area_names=[(-20, 10, -1, 'Stadelhofen Passage')],
    spots=[(-87, -4, 0.1), (-70, 10, 2.1), (-59, 21, 3.8), (-51, 18, 4.5, 'bridge'), (-18, 37, 8.5), (6, 18, 10.0), (37, -5, 12.3),
        (39, -1, 12.4), (61, -14, 14.2), (100, 15, 19.1), (127, 46, 21.1), (82, 112, 24.8), (-48, 99, 13.6), (-62, 114, 14.8),
        (-7, 118, 30.3), (49, 64, 28.2), (148, -97, 8.6), (45, -90, 2.8), (9, -39, 1.2), (0, -50, 1.1), (-10, -60, 0.9)],
    stop_names=[[5, -54, 'Zürich Stadelhofen, Bahnhof (Kreuzbühlstrasse)', 'tram'],
        [-52, -25, 'Zürich Stadelhofen, Bahnhof (Stadelhoferstrasse, west)', 'tram'],
        [-27, -37, 'Zürich Stadelhofen, Bahnhof (Stadelhoferstrasse)', 'tram']])
S('staefa', 'Stäfa', (8.72263, 47.24052), (47.2373, 8.7178, 47.2437, 8.7274), (-232, -95, 165, 90),
    ['8503107', '8576101'], {-1: (-3.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (Bahnhof)', -60, -17), ('Bahnweg (east underpass)', 125.4, -39.9, -0.91),
     ('South side (east underpass)', 109.2, -74.3, -1.1), ('Foot and cycle tunnel (south)', -201.6, 5.7, -1.2),
     ('Foot and cycle tunnel (north)', -193.3, 51.2, -0.83)],
    wl('-1;0', 120177014, 325280304), wd('0.325;-0.91', 8041135), wl('-0.91;-0.37', 5137421), wu('-1.1;-0.77', 5137419),
    wl('-1.1;-0.83', 33191560), wu('-0.74;-0.37', 268309271), wl(-1, 120177016), wu('-1;0', 1030730368), wl('-1.2', 5137322),
    wu('-1.2;-0.37', 590138172), wd('-0.54;-1.2', 1030730367), wu('-0.83;0.175', 33651183), wl('-0.51', 1030730369),
    wl('-0.51;0.05', 1030730364), wl(0, 1030401712),
    dr(1568716904, 305442526, 120177019, 7771369, 269295445, 269295433, 5137422, 1030730363, 268289711),
    tn('-1.1;-1', [35637399, 2736597312], incline='up', layer=-1), tn(-1, [2736597312, 1348076203, 2736597319], layer=-1),
    tn('-1;-0.91', [2736597319, 35637427], incline='up', layer=-1), wy([9501009758, 11685867135, 9501009772, 1348076569], foot='designated',
        highway='path', incline='up', layer=-1, level='-1.2;-1', tunnel='yes'),
    wy([1348076569, 9501009774, 384957812], foot='designated', highway='path', incline='up', layer=-1, level='-1;-0.83', tunnel='yes'),
    level_height=4.0, area_names=[(118, -58, -1, 'East underpass')], ground=[[-60, -17, 0], [-30, -20, 0], [-88, -12, 0]])
S('stammheim', 'Stammheim', (8.78844, 47.635525), (47.63203, 8.78344, 47.63903, 8.79344), (-32, -96, 56, 94),
    ['8506024', '8573203'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bahnhofstrasse / Bus stop (north)', 32.2, -20.8, -0.15), ('Bahnhofstrasse / Bahnhofweg (south)', 41.9, -68.5, -0.15),
     ('Platform 1 (south-east forecourt)', 35.2, -80.1, -0.15)],
    wd('-0.69;-1', 639068568), wu('-1;0', 639068573, 639068571), wl(0, 642195360, 709818614, 709818615, 709818617),
    wd('-0.15;-0.64', 639068578), wu('-0.15;0', 709818618), wl('-0.15', 709818626, 709818624, 709818625, 709818619, name='Bahnhofstrasse'),
    wl('-0.15', 709818627, 872066072, 495493238), dr(639068581, 639068576, 495493237, 495493239, 195962850, 477943041, 709818628, 709818616,
        1462810715, 43649801, 579285819, 1462810713, 1462810712, 1462810714, 1462810711), fu('-0.69;-0.64', [6022273456, 6022273462]),
    fu('-0.64;-0.15', [6022273462, 6022273463, 6022273464, 6022273465, 6022273466, 6672783332]),
    ft('-0.15', [6672783331, 6022273461], name='Bahnhofstrasse'), fu('-0.15;0', [6022273461, 6672783320]))
S('stein-am-rhein', 'Stein am Rhein', (8.85468, 47.65614), (47.6505, 8.8465, 47.6615, 8.8625), (-98, -80, 108, 90),
    ['8506139', '8573327'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Platforms & Bushof')},
    [('Bahnhofstrasse (station building)', 31.9, 6.2), ('Bahnhofstrasse (NE underpass & Bushof)', 46.9, -9.8),
     ('Bushof (Bahnhofstrasse SE)', 77.9, -35.0), ('Flurweg (SW underpass)', 14.9, -31.7)],
    nds(('p3-ramp-mid', 12.3, -26.0), ('conc-nw', 42.9, -7.4), ('conc-mid', 37.2, -16.4), ('conc-se', 43.1, -21.8)),
    wlw(0, 237728311, 237728310, uic='8506139'), wlw(-1, 8099759, 1030954111, indoor='yes', tunnel='yes'),
    wu('-1;0', 8099760, layer=None, step_count='25'), wu('-1;0', 8099758, layer=None), wu('-0.53;0', 639067971, layer=None),
    wl(0, 1030972378, 1006772675, incline=None), wlw(0, 765183643, 765183644, 765183645, bus='yes', uic='8573327'),
    nt(11662427386, level=0), w0(642194217, 1006772672, 1006772673, 1006772674, 1006806288, 1030972375, 1030972376, 1030972377, 1030972379,
        1174037557, 309295425, 952386871, 7771392, 952386872, 1466476281, 1544043000, 96058636, 973283434, 410617404, 972019902, 1226192437,
        829909479), dr(639067970, 526182468, 639067969, 526182466, 1254552725), fu('-1;-0.53', [9502977805, 6022270877]),
    ft('-0.53', [6022270877, 6022270880, 6022270878]), fu('-0.53;0', [6022270878, 8632100250, 6022270879]),
    tn('-1;-0.63', [5117381069, 'p3-ramp-mid'], incline='up', layer=-1), fu('-0.63;0', ['p3-ramp-mid', 6022270873]),
    fw([5117381076, 5117381068, 6022270874, 60682911], [1039041978, 7146782523], [7146782522, 7146782525], [7146782524, 7146782527],
        [7146782526, 12679472361], ['conc-se', 12679472364]),
    ft(0, [3146334309, 'conc-nw', 'conc-mid', 'conc-se', 6022270879], covered='yes'),
    ft(0, [9288450339, 13450225470, 733244759], [13450225470, 3146334309], name='Bahnhofstrasse'),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Schaffhausen'],
    extent_cut=[[-98, -80, 5, -45], [-98, -45, -35, -5], [48, 22, 108, 90], [-20, 48, 48, 90]], area_names=[(33, -26, -1, 'Underpass')])
S('stein-saeckingen', 'Stein-Säckingen', (7.948696, 47.541482), (47.536, 7.9407, 47.547, 7.9567), (-175, -96, 190, 92),
    ['8500320', '8572748'], {-2: (-12.3, 'Bahnhofweg (North Tunnel)'), -1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms, Forecourt & Bus')},
    [('Bahnhofstrasse (station building)', 8.1, 28.9), ('Bus terminal (Bahnhof A-C)', 47.5, 13.5),
     ('Südausgang (underpass south)', -22.2, -33.3, -1), ('Bahnhofweg (north tunnel)', 30.5, 82.1, -2)],
    nds(('p23_portal', -24.34, 15.06), ('p45_portal', -30.65, 2.03)), wl(0, 1271027344, ref='1', train='yes', uic='8500320'),
    wlw(0, 90690919, ref='2;3', train='yes', uic='8500320'), w0(255941170, 255941171, 256725092, 256725094, 1271027348, 668429087,
        1280041299, 668429085, 668429084, 1280041300, 1280041301, 1280041302, 839685883, 177888215, 839685877, 839685878),
    wlw(-1, 374737923, 1443036005, 1271027343, indoor='yes', layer=-1, tunnel='yes'), wd('0;-1', 186908327, 186908328),
    wu('-1;0', 88720368), wuw('-1;-0.7', 1271027347, layer=-1), wuw('-0.7;0', 184573956, layer=None),
    wlw(0, 1271027342, 1280041305, 1271027346, 1271027345, covered='yes', layer=None, tunnel=None),
    wdw('-1;-2', 668429095, indoor='yes', layer=-1, tunnel='yes'), wlw(-2, 1341014389),
    wlw(0, 668429083, bus='yes', local_ref=None, ref='A', uic='8572748'),
    wlw(0, 668429081, bus='yes', local_ref=None, ref='B', uic='8572748'),
    wlw(0, 668429079, bus='yes', local_ref=None, ref='C', uic='8572748'), dr(90691848, 186908330, 186908329, 85273488, 107160623, 261474395,
        87915922, 90686742, 1271027351, 1271027352, 1392015469, 95083716, 1270862120),
    fd('0;-0.62', [1976583628, 'p23_portal'], [1976583626, 'p45_portal'], covered='yes'),
    tn('-0.62;-1', ['p23_portal', 1976583624], ['p45_portal', 1976583619], covered='yes', incline='down', layer=-1),
    wyh([1052518137, 1052518195, 2616482410, 1937171289, 2623593767, 1052518145, 1052518161, 1052518138, 1052518163, 1780612078, 1052518165,
         1052518170, 2623593769, 2616482411, 1052518168, 1052518137],
        {'area': 'yes', 'level': '0', 'name': 'Stein-Säckingen', 'public_transport': 'platform', 'railway': 'platform', 'ref': '4;5', 'train': 'yes', 'uic_ref': '8500320'},
        [[[-62.2, 19.2], [-29.5, 3.6], [-31.1, 0.2], [-63.8, 15.8], [-62.2, 19.2]]]),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Aargau'],
    extent_cut=[[-175, -96, -50, -25], [-50, -96, 20, -45], [-175, -25, -105, 5], [-45, 55, 10, 92], [55, 35, 190, 92],
        [105, -25, 190, 35]],
    area_names=[(-6.0, 0.0, -1, 'Underpass')])
S('steinmaur', 'Steinmaur', (8.44756, 47.49007), (47.48657, 8.44256, 47.49357, 8.45256), (-160, -72, 160, 52),
    ['8503316', '8573275'], {-1: (-4.7, 'Underpass'), 0: (0.0, 'Platform')},
    [('Bahnhofstrasse (west)', -68.1, -28.3), ('Burgweg (north underpass)', 11.3, 28.9, -1.66),
     ('Lägernstrasse (south-east)', 58.0, -35.4, -0.83), ('Wagenhalde (east)', 149.4, -63.0)],
    wl(0, 118037764, 858613343, 858613344, 685318921, 438118539, 1190356775, 1190356777, 1190356781, 1190356776, 1190356782),
    wu('-1.25;-1', 432737173), wl(-1, 432737172), wu('-1;-0.60', 56004334), wu('-0.60;0', 56004333), wd('-0.60;-0.83', 438118537),
    wl('-0.83', 438118538), wu('-1;-0.83', 685318922), wl('-0.80', 708437245), wd('-0.72;0', 438118540), wl('-0.50', 708437250),
    wl(0, 432737169, 1190356778, highway='footway'),
    dr(673817407, 56004331, 438118541, 708437249, 25920697, 673828585, 118037930, 118040018, 1070761017, 885131380, 698180311),
    fu('-1.66;-1.25', [702992996, 6310215768, 305642985, 305642984]), ft('-1.25', [305642984, 1394141564, 4316823461]),
    ft(None, [443161814, 702992988]), ft('-0.80', [4358614807, 6657128152]),
    fu('-0.83;-0.80', [4358614809, 11051423710, 702992923, 11051423709, 4358614807]),
    fu('-0.80;-0.64', [4358614807, 11051423708, 702992973, 702992975]), fu('-0.64;-0.38', [702992975, 247434185]),
    ft('-0.72', [4358614812, 6657142690]), fu('-0.72;-0.50', [6657142690, 6657142688]), ft('-0.50', [6657142688, 6657142689, 6657142691]),
    spots=[(14.9, -57.7, -1.5), (-49.8, -35.1, -0.8), (-68.1, -28.3, -0.5), (58.0, -35.4, -3.9), (111.5, -61.9, -0.8), (149.4, -63.0, -0.2),
        (21.6, 31.9, -7.8), (11.3, 28.9, -7.6), (15.6, 21.3, -7.1), (25.5, 43.6, -8.3)])
S('stettbach', 'Stettbach', (8.59608, 47.39706), (47.3935, 8.59, 47.4005, 8.6025), (-125, -175, 115, 205),
    ['8503147', '8591065'], {-1: (-8.2, 'Platform'), 0: (0.0, 'Street level')},
    [('Bahnhof Stettbach (tram and bus stops)', 2, 10), ('Stettbach Süd (south stairs)', -27, -92),
     ('Chästrägerweg (north footbridge)', 97, 162)],
    wl(-1, 1529727122), wl('-1;0', 1529727123), nt(13982269962, level='-1;0'),
    wl(0, 1539354178, 1529727127, 1529727128, 1529727125, 1534489222, 1534489223, 1529727124, 1539383119), dr(1534489221),
    ft(-1, [13943045482, [28.4, 84.7], [24.1, 72.6], [19.6, 60.2], 3906444468]),
    level_height=4.0, layers=LAYERS_3, modes_from_osm=True,
    skip_edges=[['8591065', -102, -25, 'an edge on the Auenweg, a farm track with no road or stop near it'],
        ['8591065', -115, -23, 'an edge on the Auenweg, a farm track with no road or stop near it']])
S('sursee', 'Sursee', (8.098167, 47.170327), (47.1678, 8.095, 47.1732, 8.1018), (-132, -165, 115, 192),
    ['8502007', '8502998'],
    {-2: (-4.8, 'NW underpass & Velostation'), -1: (-3.5, 'Main underpass'), 0: (0.0, 'Platforms, Bahnhofplatz & Bus')},
    [('Bahnhofplatz (station building)', -3.5, 47.9), ('Bus terminal (Bays B–E)', 60.4, -48.5),
     ('Bahnhofplatz North (Bus A & F)', 8.2, 50.3), ('Pilatusstrasse (main underpass south-west)', -28.8, 10.9),
     ('Industriestrasse (NW underpass north-east)', -67.8, 147.7), ('Pilatusstrasse North (NW underpass south-west)', -125.4, 166.7)],
    nds(('bus_a_nw', 8.2, 50.3), ('bus_a_se', 15.8, 39.8), ('bus_f_nw', 15.0, 25.0), ('bus_f_se', 22.6, 14.4), ('bus_e_nw', 36.9, -3.8),
        ('bus_b_nw', 40.0, -1.3)), wlw(0, 196114911, 192750340, uic='8502007'), wlw(-1, 177521385, 177521375, 177521384, 1575919772),
    wd('0;-1', 637116729, 177521383), wdw('0;-1', 637116730), wu('-1;0', 177521371), wu('-0.63;0', 642168597),
    wlw(-2, 165883601, 1575919773, 1575919771, 1587127375), wd('-1;-2', 1575919770), wu('-2;0', 192750329),
    wd('0;-2', 637116733, 1587127374), wl(-2, 1575919767),
    wlw(0, 845787440, 1375044978, 1375044979, 1375044980, 1587127383, 1587127384, uic='8502998'), wl(0, 165883610, 177521362, 177521373,
        177521374, 177521379, 197813376, 126786271, 642168594, 642168596, 642168598, 845787441, 1130600506, 1130600507, 1130600508,
        1207702437, 1207702438, 1221475719, 1343490315, 1375044974, 1375044981, 1375044983, 1375044984, 1375044985, 1375044986, 1375044987,
        1375044988, 192750307, 1587127376, 1587127377, 1587127378, 1587127379, 324248012, 324248013, 1375044973, 29404087, 116371731),
    dr(177521381, 177521372, 1575919769, 165883609, 165883598, 1575919766, 1575919776, 1575919774, 1575919775, 1587127384, 1587127383,
        845787440, 1375044978, 637116731, 637116732, 637116769, 1206645979, 1206645980, 1206645981, 1206645983, 1221475717, 1221475718,
        126787271, 250194048, 28752346, 28752362, 1113248340, 126787265, 126787266, 1375044994, 1375044995, 1238048015, 118913183,
        1460202679, 1460202680, 1416076152, 1375044971, 1416076153, 1587127380, 29404086), fu('-1;0', [1879435345, 1879435346]),
    fw([1879435346, 1879435348], [12507171399, 11328722207], [1773949997, 11328721898, 11328721897, 12731480258, 1773949998],
        [2081285089, 14434622452, 14353140421], [1773949993, 'bus_a_nw'], [12507171399, 'bus_f_nw', 'bus_a_se'], [7890823926, 'bus_f_se'],
        [6046229047, 'bus_e_nw', 'bus_b_nw']), fd('0;-0.63', [11328722207, 1879435339]), ft('-0.63', [1879435339, 6046229045, 1879435338]),
    fd('-0.63;-1', [1879435338, 2032819938]), ft(-1, [2032819938, 1879435341]),
    tn(-2, [14353140419, 14353140420, 14434622450, 14434622440, 14353140426, 14353140417], layer=-1), fu('-2;0', [1773950007, 1773949997]),
    fu('-2;0', [1773950005, 1773950011], foot='designated'), ft(0, [1773950011, 14434622430, 1773950014, 1773950013], foot='designated'),
    fd('0;-2', [14353140421, 14434622468, 14353140419]), wy(['bus_a_se', 'bus_a_nw'], bus='yes', highway='platform', level=0, local_ref='A',
        name='Sursee Bahnhof', pt='platform', shelter='yes', uic='8502998'), wy(['bus_f_se', 'bus_f_nw'], bus='yes', highway='platform',
        level=0, local_ref='F', name='Sursee Bahnhof', pt='platform', shelter='yes', uic='8502998'),
    wy([7890823924, [48.0, -19.8], 'bus_e_nw'], bus='yes', highway='platform', level=0, local_ref='E', name='Sursee Bahnhof', pt='platform',
        shelter='yes', uic='8502998'), wy(['bus_b_nw', [51.2, -16.9], 12731480285], bus='yes', covered='yes', highway='platform', level=0,
        local_ref='B', name='Sursee Bahnhof', pt='platform', uic='8502998'),
    modes_from_osm=True, extent_cut=[[-132, -165, -35, 85], [-35, -165, 12, -52], [38, 65, 115, 192], [-45, 155, 38, 192]],
    area_names=[(-7, 10, -1, 'Main underpass'), (-80, 120, -2, 'North-west underpass'), (-20, 75, -2, 'Velostation passage')])
S('tann-duernten', 'Tann-Dürnten', (8.853165, 47.268215), (47.26421, 8.84766, 47.27222, 8.85867), (-110, -48, 92, 58),
    ['8503139'], {-1: (-5.2, 'Underpass / Hauptstrasse'), 0: (0.0, 'Platforms')},
    [('Hauptstrasse (north)', 5.4, 31.1, -1), ('Hauptstrasse / Abernstrasse (south)', 0.2, -32.8, -1),
     ('Alte Tannerstrasse (north-west)', -73.5, 47.0, -0.31), ('Alte Tannerstrasse (south-west)', -81.0, -1.8, -0.54),
     ('Eichholzstrasse (north-east)', 25.5, 45.3)],
    nds(('hs_e_s', 5.2, -9.5), ('hs_e_n', 5.2, 5.4), ('hs_w_s', -3.2, -6.5), ('hs_w_n', -3.2, 8.4)),
    wl(0, 687313981, 687313984, layer=None),
    wl(-1, 1020597473, 1344078313, 31367768, 1344078312, 1344078316, 1344078315, 1344078314, name='Hauptstrasse'),
    wu('-1;0', 1020597472, 1020634757, 1020597479), wl(0, 1020597471, 1020597478, 668859070, 34430858, 30810362, 1020597474, 1020597475),
    wd('-1;0', 1020597477), wd('-0.31;-0.75', 1187869480), wl('-0.31', 31367765), wd('-0.31;-0.35', 261986815),
    wu('-0.81;-0.75', 1020318781), wu('-0.75;-0.60', 1020318780), wd('0;-0.29', 1020318779), wu('-0.88;-0.54', 31367766),
    wl('-0.54', 1187869479), wd('-1;-0.77', 30592640, name='Abernstrasse'), wu('-0.87;-0.77', 30592664), wd('-0.54;-0.87', 30592687),
    dr(1020634758, 118337012, 1254103120, 34430859, 31367779, 603756875, 1020318778, 30810397, 1174845571, 1175744493, 1187869476, 30592652,
        34430860, 34570433, 1174707484, 1175156992),
    ft(-1, [9413518749, 'hs_e_s'], ['hs_e_n', 9413122917], [39562744, 'hs_w_s'], ['hs_w_n', 9413122934], name='Hauptstrasse'),
    tn(-1, ['hs_e_s', 'hs_e_n'], ['hs_w_s', 'hs_w_n'], name='Hauptstrasse'),
    tn('-0.75;-0.81', [11030294930, 9410631452], incline='down', layer=-1),
    tn('-0.81;-0.88', [9410631452, 349336335], incline='down', layer=-1),
    fd('-0.35;-0.60', [341570054, 9410631447, 10916603899, 9410631449], name='Alte Tannerstrasse'),
    fu('-0.35;-0.29', [341570054, 349336332]), fu('-0.29;0', [349336332, 1330944038, 2414238711, 9413122918, 349336337]),
    fd('0;-0.54', [9410631445, 9410631441, 338134337], name='Alte Tannerstrasse'))
S('thalwil', 'Thalwil', (8.56477, 47.29598), (47.292, 8.5583, 47.3, 8.5713), (-140, -130, 120, 120),
    ['8503202', '8573168'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Platforms'), 1: (6.7, 'Footbridges')},
    [('Station building (Bahnhofstrasse, lake side)', 20, 15), ('South footbridge (Gotthardstrasse)', -4, -78, 1),
     ('North footbridge', -90, 36, 1)],
    wl(-1, 379882546),
    level_height=4.0, area_names=[(-15, 12, -1, 'Underpass')],
    spots=[(-80, -40, 8.1), (-100, -60, 11.3), (-36, -88, 8.4), (-120, 0, 8.5), (20, -120, 9.0), (-60, 30, 0.5), (60, 0, -4.9),
        (80, 40, -6.4), (100, -100, -1.3), (30, 20, -0.9), (0, 40, -0.6), (50, -57, -0.4)],
    skip_edges=[['8503202', -5, -6, "edge 2: no platform in OSM, no kerb of a track 2 in SBB's data"]])
S('thun', 'Thun', (7.62954, 46.75466), (46.75, 7.6225, 46.7595, 7.637), (-165, -245, 220, 190),
    ['8507100', '8507180', '8507150'], {-1: (-4.5, 'Underpasses'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (main hall)', 54, -17), ('Aarefeldplatz (bus station)', 40, 64),
     ('Seefeldstrasse / Mönchstrasse (west underpass)', -21, -49), ('Seestrasse (Thun See)', 98, -19)],
    rt(7078740, local_ref='1;16;18', ref='1;16;18'), wt(53180406, boat='yes', name='Thun (See)', uic='8507150'),
    wl(-1, 1284513506, 1215668242, 286098014, 1215668244), wl('0;-1', 36936620, 1284513505),
    wl('-1;0', 639058753, 566756626, 566756625, 286098015), wlw('0;-1', 389306937), wlw('-1;0', 639058754, 639058755),
    wdw('0;-1', 1215668243),
    dr(389306940, 1284513507, 286098012, 286098013, 1135276242, 1482826326, 1482826328, 1482826329, 106836631, 480880726, 480880727),
    fd('0;-1', [291354114, 3924609978, 3924609980], covered='yes'), fu('-1;0', [2897362292, 2897362294], layer=-1),
    modes_from_osm=True, area_names=[(28, -40, -1, 'Main underpass'), (-75, 80, -1, 'North underpass')],
    spots=[(-90.0, 15.0, -3.8), (-65.0, -10.0, -2.4), (-145.0, 35.0, -3.4), (-164.0, 36.0, -2.6)],
    skip_edges=[['8507180', 26.6, 48.8, 'duplicate unnumbered ATLAS edge at the exact position of bus bay I']])
S('tiefenbrunnen', 'Zürich Tiefenbrunnen', (8.56195, 47.34982), (47.346, 8.556, 47.353, 8.5685), (-180, -175, 115, 155),
    ['8503004', '8576182'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Street level')},
    [('Lake side (tram and bus stops)', -60, 20), ('Seefeldstrasse (east end of the underpass)', -1, 60)],
    nds(('lift_top', -9.6, 69.0)), wl(-1, 79298847), wl('0;-1', 79227445, 78605536), nt(11933833486, level='-1;0'),
    fw([11933833486, 'lift_top'], [5426983679, 'lift_top', 8764755184]),
    level_height=4.0, layers=LAYERS_3,
    extent_cut=[[94, -100, 115, -40], [60, -40, 115, 10], [31, 10, 115, 60], [2, 60, 115, 100], [-20, 100, 115, 155]],
    area_names=[(-50, 48, -1, 'Underpass')],
    skip_edges=[['8503004', 17, -52, "no track, stop position or platform 39 in OSM or in SBB's list"],
        ['8576182', -48, 63, 'a tram and bus edge on train platform 1'],
        ['8576182', -14, 61, 'a tram and bus edge with no stop, platform or tram track near it']])
S('turgi', 'Turgi', (8.25376, 47.49167), (47.4875, 8.247, 47.496, 8.2605), (-158, -88, 158, 108),
    ['8503503', '8503877'], {-1: (-4.2, 'Underpasses'), 0: (0.0, 'Platforms & Bus')},
    [('Bahnhofareal (Avec & Bus)', -45.4, 49.4), ('Bahnhofstrasse (north underpass)', -26.2, 70.6),
     ('Bahnhofstrasse / Poststrasse (north-east)', -4.3, 78.6), ('Weichlenstrasse (south ramp)', -80.5, -17.6)],
    rt(13393754, 13393753, 13393752, level=0, uic='8503503', wheelchair='yes'), wlw(0, 693351600, uic='8503877'),
    wlw(-1, 998149825, 998149831, 998149832, 998149833, 998213347, 998213348, 998213349, incline=None),
    wuw('-1;0', 221323434, 221323437, 221323423),
    wu('-1;0', 221323427, 221323430, 221323428, 221323426, 221323425, 220694083, 220694084, 220694086),
    wlw(-1, 220694085, 998149826, 998149827), wlw(0, 998149828, 998149829, 998149830, 642112113, 642112114, 642112115, 642112116, 642112117,
        998149843, 998149844, 998149845, 100968372, 1550493156, 1550493157, 1550493158, 221323606, 694512881, incline=None),
    dr(693351601, 100961126, 28732869, 221323429), fw([6509190334, 9216239916],
        [14102514433, 9216520217, 4524014960, 9216429316, 6509190335], [9216429316, 2303575323], [2297865758, 14102514445],
        [2358090097, 11910506984]), fd('0;-1', [315569785, 315569787, 2303575316]),
    tn(-1, [2303575316, 2303575326, 2303575340, 2303575319, 2303575300], layer=-1), stp('-1;0', [2303575300, 2358090097]),
    extent_cut=[[-158, -88, -75, -20], [85, 45, 158, 108], [-158, 88, -80, 108]],
    area_names=[(-55, 35, -1, 'West underpass'), (40, -19, -1, 'East underpass')])
S('uerikon', 'Uerikon', (8.75196, 47.23571), (47.232, 8.7465, 47.2395, 8.7575), (-180, -30, 180, 48),
    ['8503108', '8576057'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Street level')},
    [('Stationsstrasse (bus stop, station building)', 63.5, 31.6), ('Untere Stationsstrasse (east)', 98.7, 23.4),
     ('Schoorensteig (south underpass)', 62.7, -7.2, -1), ('Rietlirain (south-west)', 45.6, -18.5, -0.44)],
    wl(-1, 639052837), wu('-1;0', 639052841, 639052842), wd('-1;0', 25771034), wu('-0.42;0', 639052840), wd('-0.44;0', 25771031),
    wt(397468564, highway='unclassified'), dr(639052839, 25771033, 1034229093, 25771032),
    fd('-0.42;0', [11879791580, 6022122195, 11879791585, 6022122197]), fd('-1;-0.42', [6022122197, 6022122196, 6022122194]),
    ft(-1, [281076269, 7118678798, 7118678797], name='Schoorensteig'),
    fu('-1;-0.44', [7118678797, 2622427285, 281076268], name='Schoorensteig'),
    level_height=4.0, extent_cut=[[105, 30, 180, 48]],
    spots=[(-50.0, -17.0, 1.0), (65.8, 36.0, -0.6), (72.7, 37.5, -0.5), (98.7, 23.4, -0.7), (-50.0, 36.0, 0.9)])
S('uetikon', 'Uetikon', (8.67964, 47.25868), (47.2555, 8.6748, 47.2619, 8.6844), (-150, -100, 170, 95),
    ['8503105', '8587951'], {-1: (-3.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Bahnhof)', -60, 62), ('Weihernweg (north)', 118.2, -31.1), ('Weihernweg (lake side)', 146.7, -80.5, -1)],
    wl(-1, 72016762), wl('-1;0', 115613726, 72016761), wu('-1;0', 639052581), wu('-1;-0.52', 592786902), wl('-0.52;0', 592786903),
    wu('-0.52;0', 639052582), wd('-1.03;-0.85', 72016880), wl('-0.93;0', 1124149449), dr(35779545),
    level_height=4.0,
    extent_cut=[[20, 0, 170, 95], [-30, 60, 20, 95], [80, -15, 110, 0], [-150, -100, -80, 10], [-80, -100, -20, -15], [-20, -100, 40, -40],
        [40, -100, 100, -62]],
    spots=[(95.7, -21.0, 1.9), (118.2, -31.1, 0.0), (139.0, -38.7, -1.9), (146.7, -80.5, -3.4)])
S('urdorf', 'Urdorf', (8.43523, 47.39112), (47.3876, 8.43, 47.3946, 8.4404), (-186, -108, 178, 52),
    ['8502220'], {-1: (-4.8, 'Underpass'), 0: (0.0, 'Street level')},
    [('Stationsstrasse (station building)', -20.8, -32.1), ('Bahnhofstrasse (west crossing)', -137.3, -91.8),
     ('East path (platform 2)', 170.9, 41.7)],
    wl(-1, 86039471), wd('-1;0', 86039451, 86039485), wu('-1;0', 86039469), wl(0, 86039470, incline=None, step_count=None),
    dr(86039477, 934977443, 25905811, 86039484), stp('-1;0', [998439007, 8664354223, 998438947], step_count='30'),
    ft(None, [998438884, 11921915699]),
    level_height=4.0, extent_cut=[[-100, -108, 178, -50], [-186, 15, 115, 52]])
S('urdorf-weihermatt', 'Urdorf Weihermatt', (8.43029, 47.38093), (47.3772, 8.4248, 47.3847, 8.4358), (-80, -180, 95, 165),
    ['8502229', '8590834'], {-2: (-8.0, 'Uitikonerstrasse'), -1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus stop (Urdorf Weihermatt, Bahnhof)', -32.5, -91.9, -2), ('In der Breiti (west underpass)', 16.6, -92.4, -1.43),
     ('Uetlibergweg (east ramp)', 38.6, -42.0), ('Uitikon / south access (platform 2)', 70.8, -170.6, -0.44)],
    wl(-1, 38771088), wu('-0.93;-0.84', 45020874), wu('-0.84;-0.53', 1186854693), wl('-0.53', 1186854695), wu('-0.53;-0.26', 1186854694),
    wl('-0.26', 1186854691, 45020875), wu('-0.26;0', 1186854692), wl(0, 1186854690), wu('-1.43;0', 83019634),
    wl('-1.78', 1382823635, 1382823634, 1382823633, 38914003), wu('-2;-1.78', 85985730), wl(-2, 85985744), wu('-0.44;0', 83019624),
    wd('-0.16;0', 45020877), dr(38771086, 37888326, 38771087, 38914004), fw([459794950, 459794953]),
    fd('-0.93;0', [459794953, 462271802, 1318982295, 1318982292, 11022666896]), fd('-1;-0.93', [11022666896, 459794956]),
    wy([283220435, 283220429, 570818144, 459794950], highway='track', level=0, name='Uetlibergweg'),
    wy([459794950, 1318982297, 283220432], highway='track', incline='down', level='-0.26;0', name='Uetlibergweg'),
    wy([283220432, 1318982284, 283220431, 570802487], highway='track', incline='up', level='-0.26;-0.16', name='Uetlibergweg'),
    wy([570802487, 569036400, 569036401, 569036402, 569036398, 286406657], highway='track', level='-0.16', name='Uetlibergweg'),
    fd('-1.43;-1', [459794958, 10175221298, 965933118], name='In der Breiti'),
    fd('-1.78;-1.43', [965933118, 1318982286], name='In der Breiti'), ft(-2, [283803393, 998029473]),
    wy([462271097, 12802766819, 283803405, 1318982273, 283803406, 965933093], highway='unclassified', incline='up', level='-1.78;-0.44',
        name='Uitikonerstrasse'),
    wy([965933093, 11022666891, 283803410, 1318982267, 3865294232, 11022666887, 1318982260, 569036399, 283803413, 286406657],
        highway='unclassified', incline='up', level='-0.44;0', name='Uitikonerstrasse'),
    extent_cut=[[-80, -35, -35, 145], [-80, -180, -50, -110]],
    spots=[(-70.0, -65.0, -9.3), (-10.7, -118.9, -7.2), (42.7, -161.2, -4.9), (-20.1, -41.9, -4.6)])
S('uster', 'Uster', (8.718, 47.3509), (47.3464, 8.7122, 47.3544, 8.7252), (-165, -125, 165, 150),
    ['8503125', '8573504'], {-1: (-4.9, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (south-west side, main underpass)', 14, -38), ('Industriestrasse (north-east side, main underpass)', 24, 60),
     ('South-east underpass', 113, -119), ('North-west underpass', -118, 106)],
    dr(1029365480), tn(-1, [313359278, 638334465], layer=-1), ft(None, [638334465, 9490299590], layer=-1, tunnel='yes'),
    level_height=4.0, area_names=[(11, -12, -1, 'Underpass')],
    spots=[(9.6, 19.9, -2.8, 'bridge'), (8.6, 34.2, -1.9), (20.8, 48.8, -0.3), (-50, 0, 0.3), (-100, 20, -0.4), (-30, -50, -1.0),
        (-120, -60, -1.9), (0, -60, 0.4), (60, -80, 0.5), (-80, -20, -0.7)],
    ground=[[24, 60, 0], [40, 80, 0], [60, 30, 0], [-40, 60, 0], [100, 60, 0], [-100, 120, 0], [150, 20, 0]])
S('uznach', 'Uznach', (8.97982, 47.22425), (47.219, 8.971, 47.2295, 8.9885), (-168, -68, 212, 76),
    ['8503116', '8574473'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building & Bus A/B)', 61.6, 21.0), ('Bus C / Bahnhofstrasse', 63.5, 31.0),
     ('Eisenbahnstrasse West (Bus unnumbered)', -21.9, 50.9), ('Bahnhofstrasse East (Platform 1)', 117.5, -11.5),
     ('Escherstrasse South (underpass exit)', 81.9, -56.8, -0.53)],
    nds(('bus-c', 63.5, 30.95), ('bus-unnum', -21.92, 50.85), ('bus-unnum-jct', -21.0, 56.3), ('p23-ramp-portal', 61.5, -18.8),
        ('p23-stair-foot', 80.5, -24.4)), wlw(0, 242972805, uic='8503116'), rt(13324412, level=0, uic='8503116', wheelchair='yes'),
    wlw(0, 1254890324, area='yes', uic='8503116'), wlw(0, 762831491, ref='A', uic='8574473'), wlw(0, 150886026, ref='B', uic='8574473'),
    wlw(-1, 7739013, indoor='yes', tunnel='yes'), wlw(-1, 1560291411), wdw('0;-1', 1190443212, layer=None), wu('-1;0', 7739006),
    wu('-0.45;0', 1560291405), wd('-0.84;-1', 1560291410), wlw('-0.84', 1096805570), wu('-0.84;-0.53', 7739005),
    wlw('-0.53', 7739003, 1568761703), wd('0;-0.53', 1568761704), w0(1266398164, 1567948439, 1567948440, 1560291404, 1560291406, 7739011,
        1560291407, 1443251429, 1443251430, 1443251431, 1443251434, 1443251435, 1567948438, 1567948441, 1567948442, 1443250289, 1567948423,
        1567948436, 1567948437, 1567948424, 1567948425, 1018544078), dr(1018544077, 787966040, 18114608, 7739007, 7739012, 5458046, 5055036,
        5056292, 5056293, 5056294, 5147783, 5458045, 5458047, 24570298, 150595170, 150886025, 992517136, 992517139, 992517140, 1106328199,
        1351291508, 220533674, 1096805522, 1096805523, 1096805561, 1482226068, 1443251432, 1443251433, 1567948427, 1567948433, 1567948422,
        1213527795, 220534163), wy([[59.5, 32.0], 'bus-c', [67.5, 29.8]], bus='yes', highway='platform', level=0, local_ref='C',
        name='Uznach, Bahnhof', pt='platform', ref='C', uic='8574473'), fw([1637506590, 'bus-c'], ['bus-c', 13243528000],
        [7128146831, 11763105825], [1637506591, [34.0, 46.5], 13243528001], ['bus-unnum', 'bus-unnum-jct'],
        [13243528014, 'bus-unnum-jct', 9394576301], [9394576301, 13243528001],
        [56405178, 56405176, 11763105829, 7128146843, 7128146829, 7128146828, 7128146830]), wy([[-26.0, 52.0], 'bus-unnum', [-17.5, 49.6]],
        bus='yes', highway='platform', level=0, name='Uznach, Bahnhof', pt='platform', uic='8574473'),
    fd('0;-0.67', [7366890437, 'p23-ramp-portal']), tn('-0.67;-1', ['p23-ramp-portal', 187156781], incline='down', indoor='yes'),
    tn(-1, [187156781, 'p23-stair-foot'], [56405212, 56405154], indoor='yes'), stp('-1;0', ['p23-stair-foot', 9170039096]),
    fu('-1;-0.45', [56405154, 56405160]), ft('-0.45', [56405160, 56405199, 56405161]), fu('-0.45;0', [56405161, 56405181, 56405178]),
    ft('-0.84', [14195550204, 56405150]), fu('-0.84;-0.53', [56405150, 56405145]), ft('-0.53', [56405145, 12501695143, 56405138]),
    ft('-0.53', [56405138, 56405173, [23.86, -39.88], [-50.83, -16.42], 14289605652], name='Escherstrasse'),
    modes_from_osm=True, extent_cut=[[-168, -68, -74, -22], [-168, 56, -78, 76], [132, 22, 212, 76], [126, -68, 212, -46]],
    area_names=[(74.2, -22.5, -1, 'Underpass'), (50.0, 14.0, 0, 'Bahnhofplatz')])
S('vevey', 'Vevey', (6.84306, 46.46353), (46.4595, 6.8365, 46.4675, 6.8505), (-215, -190, 225, 178),
    ['8501200', '8579174', '8511667'], {0: (0.0, 'Street level'), 1: (4.3, 'Platforms')},
    [('Place de la Gare (main underpass)', 29.5, -87.7), ('Place de la Gare (west / Manor)', -52, -30),
     ('Passage Saint-Antoine (south)', -111.5, 37.2), ('Rue des Deux-Gares (north)', 16.2, 26.0, 1),
     ('Rue des Bosquets (east underpass)', 120.8, -49.7, 1)],
    wl(1, 274642392, 1085616456, 35424639, 31899749, 995181459, 948961333, 995181461, 1085617707, 31899753, 1144317256, 35424647, 274648915,
        1147327194), rt(9036178, level=1), rt(16030942, level=1, uic='8501200'),
    wl(0, 274652894, 1277619326, 1420151068, 647503135, 370156686, 370156681, 153886061, 153886062, 35424645),
    wl(0, 735134283, highway='footway', incline=None), wd('0;1', 1420151067, 735133509, 35424753, 35424664),
    wu('0;1', 638982441, 370156687, 1144317257, 584468450, 584468451, 35424754), wuw('0;1', 274652893, 647503133, 584468449),
    nt(10880426761, 10880428662, level='0;1', wheelchair='yes'), wu('0;0.16', 1013508584), wl('0.16', 1013508582, 1013508575),
    wu('0.16;0.28', 1013508574), wd('0.16;0.28', 1013508576), wl('0.28', 1013508577), wu('0.16;1', 326728905), wu('0;0.5', 1128404393),
    wl('0.5', 1128404394, 642102093), wd('0.5;0.58', 1367281289), wd('0.58;0.66', 642102092, highway='steps'),
    wu('0.66;0.78', 1367281287, highway='steps'), wu('0.78;1', 642102088), wu('0.66;0.84', 642102090, highway='steps'),
    wu('0.84;1', 1367281288), wd('0.5;1', 735133510), wd('0;0.5', 735133511), wl(0, 31899756, 32473967, highway='footway'), dr(1385448050,
        1170483945, 1170483944, 1170483943, 32473968, 32884424, 647503144, 647503145, 326728665, 330490852, 330492039, 330492040,
        1010240575, 342858257, 1536905018, 1444671667), ft(1, [5586908252, [-89.4, 45.3]]),
    fw([9350641766, 9259232654], [365114010, 365114005], [370383100, 8977337653]), fu('0;0.5', [365114005, 365114007]),
    level_height=4.3,
    extent_cut=[[55, 45, 225, 178], [127, -55, 225, 45], [155, -135, 225, -55], [-215, -190, -125, -135], [-215, -135, -175, -35]],
    area_names=[(49, -66, 0, 'Main underpass'), (-20, 10, 0, 'West underpass'), (-95, 62, 0, 'Passage Saint-Antoine'),
        (112, -94, 0, 'East underpass')])
S('visp', 'Visp', (7.88199, 46.29401), (46.2895, 7.8745, 46.2985, 7.89), (-200, -68, 248, 122),
    ['8501605', '8571075', '8581852'], {0: (0.0, 'Street level'), 1: (4.6, 'Platforms')},
    [('Bahnhofplatz (main underpass south)', -28, -34), ('Bahnhof Süd (bus station)', -82, -42),
     ('Bahnhof Nord (main underpass north)', -28, 60), ('Bahnhof Nord (Kleegärten)', -5, 102), ('East underpass (south)', 61, -23)],
    nds(('terb-sw', 48.0, -45.5), ('terb-se', 63.0, -45.5), ('bus-o', 86.9, -39.5)), wl(1, 530832329), wl('0;1', 530832339),
    wl(0, 175567001), nt(8946214567, 9826364130, 9826364131, level=0), dr(1346958011),
    ft(0, [429340416, 1861402436, 'terb-sw', 'terb-se', 2461954754, 'bus-o', 429340210], name='Terbinerstrasse'),
    level_height=4.6, extent_cut=[[115, 62, 248, 122]], area_names=[(-28, 10, 0, 'Main underpass'), (59, 5, 0, 'East underpass')])
S('waedenswil', 'Wädenswil', (8.67522, 47.22931), (47.2253, 8.6687, 47.2333, 8.6817), (-130, -130, 110, 110),
    ['8503206', '8503798'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bus station (town side)', -25, 15), ('Gerbestrasse (north underpass)', -89, 4),
     ('Seeplatz (lake side, north underpass)', 18, 37, -0.24), ('Lake side (south underpass)', 55, -37, -0.22)],
    wt(89688049, ref='1;9'),
    level_height=4.0, area_names=[(8, 42, -1, 'North underpass'), (30, -50, -1, 'South underpass')],
    spots=[(60, -40, -1.3), (70, 0, -1.5), (20, 40, -1.0), (7, 60, -0.4), (-89, 4, -1.6), (14, -76, -3.8)],
    ground=[[-30, -5, 0], [-60, 30, 0], [-50, -60, 0], [0, -90, 0], [-40, -10, 0]])
S('wallisellen', 'Wallisellen', (8.59193, 47.41272), (47.4087, 8.5854, 47.4167, 8.5984), (-150, -150, 240, 150),
    ['8503129', '8587655'], {-1: (-4.5, 'Underpass'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz (west underpass)', 13, 1), ('Bahnhofplatz (east underpass)', 130, -29),
     ('Richtistrasse (west underpass)', 0, -87, -0.36), ('Richtiring (east underpass)', 150, -108, -0.3)],
    wl(-1, 55640880), wl('-1;0', 108022573, 108022592),
    level_height=4.0, area_names=[(20, -30, -1, 'West underpass'), (154, -75, -1, 'East underpass')],
    spots=[(0, -87, -1.8), (-16, -118, -1.9), (30, -100, -1.7), (46, -137, -1.7), (-135, -137, -2.8), (100, -149, -1.9), (124, -98, -1.3),
        (150, -110, -1.2)],
    ground=[[13, 1, 0], [60, 20, 0], [130, -29, 0], [-30, 20, 0]])
S('wankdorf', 'Bern Wankdorf', (7.4655, 46.9672), (46.965, 7.461, 46.9695, 7.4695), (-240, -120, 190, 150),
    ['8516161', '8590129', '8595543'], {0: (0.0, 'Street level'), 1: (8.3, 'Footbridge')},
    [('Max-Dätwyler-Platz', -75, -50), ('Rosalia-Wenger-Platz', -73, 72), ('Stauffacherstrasse (bridge)', 130, -82, 1)],
    layers=['sectors.json', 'spans.json', 'boards.json', 'furniture.json'], extent_cut=[[-240, 85, -140, 150]],
    ground=[[72, -37, 0], [152, -63, 0], [100, -45, 0]], structures=[[135, -71, 1]])
S('wattwil', 'Wattwil', (9.0863, 47.2993), (47.294, 9.078, 47.3045, 9.0945), (-82, -212, 136, 95),
    ['8506200', '8574008', '8578554'], {-1: (-3.9, 'Underpasses'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz (station building & Bus A/B)', 26.0, 22.0), ('Bahnhofplatz North (north underpass)', 13.4, 44.5),
     ('Rickenstrasse East (Bus Bahnhof West)', -46.0, 7.0, 0.38), ('Rickenstrasse West (west ramp)', -69.2, 20.2, 0.18),
     ('Bahnhofstrasse South (south underpass)', 116.3, -123.2), ('Rollenstrasse (south underpass west ramp)', 56.9, -193.5)],
    nds(('nup-e', 6.7, 32.11), ('p23-portal', -6.34, 16.7), ('p45-portal', -17.0, 5.6), ('p45-top', -5.4, -15.4)),
    wlw(0, 91276612, 91276605, 91276601, uic='8506200'), wlw(0, 205975963, bus='yes', ref='A;B', uic='8574008'), wu('-1;-0.44', 91276591),
    wu('-0.44;0', 91276603), wd('0;-1', 419638177, layer=None, tunnel=None), wu('-1;0', 91276595), wdw('-0.51;-1', 37535055),
    wlw('-0.51', 37535062, indoor='yes'), wlw('-0.51', 625153283, 625153284), wu('-0.51;0.38', 37535054), wd('0.38;-0.51', 37535057),
    wlw('0.38', 37535053, 37535056), wu('-0.51;0.18', 37535059), wlw('0.18', 37535060),
    nt(12431289474, bus='yes', level='0.38', uic='8578554', wheelchair='yes'), wlw(-1, 227817204, indoor='yes', tunnel='yes'),
    wu('-1;0', 227817193, 227817197, highway='steps', layer=None), wd('0;-1', 956155526), wlw(0, 1559380519, layer=None),
    nt(14185557318, level='-1;0', wheelchair='yes'), wuw('-1;0', 618367523), w0(227817211, 419638184, 419638201, 625153243, 229203501,
        419638161, 419638200, 91277558, 975288489, 797892333, 419638163, 625153289, 625153295, 1565015925, 1565015926, 1565011547,
        1565011548, 1565010967, 956155527, 642088375, 642088376, 642088377, 642088394, 642088395, 419638194), dr(37535058, 91276593,
        91276614, 91276589, 642088374, 37535061, 37535052, 625153288, 625153269, 625153278, 608686060, 608686055, 608686056, 608686057,
        608686058, 608686059, 608686062, 419638172, 608686042, 220754163, 876310038, 876310039, 202577701, 202577702, 202577703, 956155482,
        943592548, 956155525, 956155500, 101697291, 385224744, 385224927, 419638197, 419638186, 625153478, 625153250, 625153252, 419638205,
        199351281, 419638192, 625153282, 625153296, 625153297),
    tn(-1, [439567491, 1059687140, 1059686924, 4196639428, 'nup-e'], indoor='yes', layer=-1),
    tn(-1, ['nup-e', 1059686919], [3808823247, 14185557318], indoor='yes'),
    tn('-1;-0.60', [1059686924, 'p23-portal'], incline='up', indoor='yes'), fu('-0.60;0', ['p23-portal', 1059687088]),
    fw([6045669110, [-6.5, 24.5], [-2.0, 16.5], 6045669113], [6045669109, [-13.0, 21.0], [-8.5, 13.0], 6045669112],
        ['p45-top', [-9.5, -14.0], [-14.0, -5.5], 1113708039], ['p45-top', [-2.5, -13.5], [-7.5, -4.5], 6045669108]),
    tn('-1;-0.70', [1059687140, 'p45-portal'], incline='up', indoor='yes'), fu('-0.70;0', ['p45-portal', 'p45-top']),
    fu('-0.51;0.18', [439567472, 439567494, 5902632886]),
    ft('0.38', [5902632978, 8849255001, 12431289474, 5902632977], name='Rickenstrasse'),
    ft('0.18', [5902632886, 8849255000, 8849254999, 5902632885], name='Rickenstrasse'),
    modes_from_osm=True,
    extent_cut=[[-82, 42, -38, 95], [62, 45, 136, 95], [-82, -212, -26, -32], [-26, -212, 22, -135], [84, -95, 136, 45],
        [96, -212, 136, -148]],
    area_names=[(-10.0, 23.0, -1, 'North underpass'), (72.0, -146.0, -1, 'South underpass')])
S('weinfelden', 'Weinfelden', (9.10472, 47.56664), (47.562, 9.096, 47.5715, 9.114), (-186, -118, 232, 98),
    ['8506105', '8573286', '8594773'], {-1: (-3.7, 'Underpasses'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz (station building)', 98, -27), ('Bahnhofplatz West (Bus E & West underpass)', -9, 39),
     ('Bahnhofstrasse East (East underpass ramp)', 129, 20), ('Schützenstrasse East (East underpass & south bus)', 82, -85),
     ('Schützenstrasse / BBZ', 22, -33), ('Schützenstrasse West (West underpass ramp)', -51, 12)],
    rt(10301906, 10301777, level=0, uic='8506105'), wl(0, 26924097, area='yes', uic='8506105'), wlw(0, 763903014, ref='A', uic='8573286'),
    wlw(0, 763903015, ref='B', uic='8573286'), wlw(0, 763903016, ref='C', uic='8573286'), wlw(0, 763903018, ref='D', uic='8573286'),
    wlw(0, 763903017, ref='E', uic='8573286'), wl(-1, 912502343), wuw('-1;0', 576274320, 26927321, 26924599),
    wu('-1;0', 26924594, 26924595, 26924596, 26924597, 587567673, 638969943), nt(11450607279, level='-1;0', wheelchair='yes'), wl(0,
        1122052250, 1122052249, 1511510940, 1511510938, 1511510939, 638969938, 407313543, 27184030, 201390188, 1023669298, 96021408,
        745956469, 1071665261, 587577594, 961233332, 583331305, 964502971, 952657482, 587577591), wu('-0.58;0', 587567671),
    wl(0, 407313534, 638969939, 638969940, 745956468, 587567667, 587577581, incline=None),
    dr(1233912799, 745962211, 587567674, 912499893, 912499898, 912499900, 952655392, 968747957, 1473163618, 968747956, 960691378),
    ft(0, [8887132787, 7136724020, 7136724022, 7136724026, 7136724023, 7526670772], name='Bahnhofplatz'),
    fw([7136724018, 5527608354], [7136724017, 7938026391], [11450607279, 12052923661, 11450607278], [13814740034, 13814740033]),
    tn(-1, [11450607275, 11450607279], [5612376536, 5612376532, 5612376535], layer=-1), fu('-1;0', [5612376535, 5612376534]),
    fd('0;-0.58', [5612376539, 5612376538], covered='yes'), ft('-0.58', [5612376538, 6981283618, 5612376537], covered='yes'),
    fd('-0.58;-1', [5612376537, 5612376536], covered='yes'),
    extent_cut=[[-186, -118, -32, -12], [-32, -118, 52, -62], [25, 45, 232, 98], [142, 22, 232, 45], [-186, 80, -70, 98]],
    area_names=[(98, -42, -1, 'East underpass'), (-22, 16, -1, 'West underpass')])
S('wettingen', 'Wettingen', (8.31494, 47.46003), (47.4545, 8.3065, 47.4655, 8.3235), (-145, -205, 175, 125),
    ['8503505', '8507590', '8590304'],
    {-2: (-4.8, 'Alberich-Zwyssigstrasse underpass'), -1: (-3.6, 'Central underpass'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz (Bus A–B & station building)', 58, -16), ('Bahnhofstrasse (Bus C–D)', 130, -46),
     ('Schwimmbadstrasse (Bus Wettingen Bahnhof)', 17, -84, -0.5), ('Alberich-Zwyssigstrasse (NE underpass)', 164, 8)],
    nds(('up-sw', 28.6, -50.1)), wlw(0, 114538435, 114538426, 114538431, uic='8503505'),
    wlw(0, 693037213, bus='yes', ref='A', uic='8507590'), wlw(0, 693037212, bus='yes', ref='B', uic='8507590'),
    wlw(0, 1488703192, ref='C', uic='8507590'), wlw(0, 1488703191, ref='D', uic='8507590'),
    wlw('-0.5', 693037235, 693037238, uic='8590304'), wuw('-0.81;-0.5', 1251540523), wuw('-0.94;-0.5', 1251540524),
    wuw('-1;0', 357280721, 271577520), wd('0;-1', 53720868), wu('-1;0', 271577517, 271577518, 271577521),
    nt(2765302884, level='-1;0', wheelchair='yes'), wlw(-2, 375712376, oneway=None, tunnel='yes'), wlw(-2, 53486803, oneway=None),
    wlw(-2, 53486804, foot='yes', highway='path', oneway=None, tunnel='yes'), wt(24645548, oneway=None, wheelchair='yes'),
    wdw('0;-0.65', 684874729, oneway=None), wdw('-0.65;-2', 53486798, oneway=None, tunnel='yes'), wu('-2;0', 114536734, 114536737),
    wdw('-1.5;-2', 53372010), wlw(0, 357282494, highway='footway'),
    dr(271577523, 270819704, 114538433, 1251540520, 53372009, 33643501, 53486806, 33643504, 1450220943),
    fw([13646503123, 1276688727], [13646503125, 8867267878], [6045643308, 2765302884, 6045643306]),
    ft('-0.5', [6506448727, 674932821], [6506448728, 410111663]), tn(-1, [2765302891, 2765302883, 2765302880, 'up-sw'], layer=-1),
    fu('-1;-0.53', ['up-sw', 2757967067, 2757967064, 2757967056, 674932823]), fu('-0.53;0', [674932823, 676761270, 1297234854]),
    tn(-1, [2765302883, 2765302884]), stp('-2;0', [1297234960, 1297234928, 1297234938]),
    wy([674932821, 674932823], foot='designated', highway='path', level='-0.5;-0.53'),
    wy([674932823, 674932824], foot='designated', highway='path', incline='down', level='-0.53;-1.5'),
    wy([674932824, 11634003680, 674932825], foot='designated', highway='path', incline='down', level='-1.5;-2'),
    level_height=4.0, extent_cut=[[-145, -205, -28, -95], [60, -205, 175, -142], [88, 35, 175, 125], [-25, 92, 88, 125]],
    area_names=[(40, -37, -1, 'Central underpass'), (76, -75, -2, 'Alberich-Zwyssigstrasse underpass')],
    spots=[(17.0, -84.0, -1.6), (25.7, -73.5, -1.9), (43.2, -125.3, -4.9), (36.6, -151.5, -4.8), (39.8, -193.3, -4.3), (19.3, -146.6, -3.2),
        (2.4, -117.6, -2.9), (-22.5, -82.5, -3.4), (79.8, 10.1, 1.7)],
    ground=[[57.9, -15.8, 0], [74.3, -11.0, 0], [105.3, -25.0, 0], [136.5, -40.7, 0], [164.0, 8.2, 0]],
    skip_edges=[['8503505', 1.5, 8.8, 'disused middle platform (OSM disused:railway=platform, siding track 2, no SBB BehiG kerb or access)']])
S('wetzikon', 'Wetzikon ZH', (8.79229, 47.31803), (47.314, 8.7858, 47.322, 8.7988), (-170, -120, 120, 150),
    ['8503123', '8576105', '8594731'], {-1: (-4.9, 'Underpass'), 0: (0.0, 'Street level')},
    [('Station building (Poststrasse, bus station)', -10, 30), ('Guyer-Zeller-Strasse (south side)', -55, -36),
     ('North-west underpass (Morgenstrasse)', -135, 75)],
    wl(-1, 34797649, 97239172, 97239151, 97239170, 368714815), wl('-1;0', 128476017, 128476027, 97239164, 97239169),
    level_height=4.0, spots=[(-40, -45, -2.8)], ground=[[-28, -80, 0], [-64, -2, 0], [-55, -36, 0], [-130, 66, 0], [-40, 45, 0]])
S('wiedikon', 'Zürich Wiedikon', (8.52199, 47.37247), (47.369, 8.516, 47.376, 8.5285), (-140, -150, 195, 130),
    ['8503011', '8573710'], {-1: (-7.1, 'Platforms'), 0: (0.0, 'Street level')},
    [('Station building', 128, -103), ('North-west stairs', -112, 110)],
    wl('-1;-0.26', 111021516, 46153023), wl('-0.26;0', 922906896), ft(0, [8567360661, 8567360663], [8567360662, 8567360663], indoor='yes'),
    level_height=4.0, layers=LAYERS_3)
S('wiesendangen', 'Wiesendangen', (8.77559, 47.525065), (47.52156, 8.77059, 47.52857, 8.78059), (-88, -140, 108, 150),
    ['8506017', '8576227'], {-1: (-4.3, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Bus station / Alte Frauenfelderstrasse', -8.0, 77.7, -1), ('South-east underpass', 45.0, 46.6, -1),
     ('Stationsstrasse (south-east path)', 100.1, 143.3, -1.45), ('P+R car park (north-west)', 21.8, 75.7)],
    wl(-1, 81043665, 757798152, 34869560), wt(81043658, 687132262, 173343851, 173343859, name='Alte Frauenfelderstrasse'), dr(638256327,
        757798150, 81043648, 757798151, 757798149, 757798148, 81043674, 34869562, 81043651, 173343862, 81043672, 106245496, 133954069,
        137122150, 1240309541, 1240309542), fu('-1;0', [944674925, 6015594340]),
    stp('-1;0', [7077115808, 944674984], [7077115805, 944675068]), ft(None,
        [944674865, 1223047778, 11523635241, 11523635240, 11523635238, 11523635237, 11523635239, 11523635236, 11523635234, 1223048283,
         11523635235, 11523635242, 11523635243, 11523635233, 11523635244, 7077115801, 11523635246, 11523635245, 11523635247, 944674900,
         11523635248, 11523635250, 11523635251, 7077115800, 11523635249, 11523635252, 11523635253, 944675037]),
    spots=[(-1.8, 74.1, -4.5), (-8.0, 77.7, -4.7), (-1.7, 86.8, -4.7), (-15.9, 66.2, -4.9), (-14.9, 85.0, -4.9), (-27.7, 66.6, -5.1),
        (-22.9, 64.8, -5.0), (-11.7, 81.6, -4.8), (-7.3, 88.2, -4.7), (4.9, 100.0, -4.5), (15.0, 125.9, -4.1), (34.7, 146.9, -3.1),
        (11.5, 80.2, -0.6), (21.8, 75.7, -0.6), (32.0, 92.9, -0.5), (28.7, 113.6, -1.0), (38.4, 133.6, -2.3), (40.0, 49.6, -4.0),
        (45.0, 46.6, -4.0), (57.6, 62.9, -5.4), (67.8, 78.2, -5.9), (89.6, 125.1, -5.3), (100.1, 143.3, -6.3)])
S('wil-sg', 'Wil SG', (9.0408, 47.46233), (47.458, 9.032, 47.467, 9.05), (-205, -128, 224, 106),
    ['8506206', '8573602', '8578826'], {-1: (-4.1, 'Underpasses'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz (station building)', 72, 26), ('Bahnhofplatz East (Bus A-H)', 55, 48),
     ('Bahnhofplatz West (Bus L & West underpass)', -46, 27), ('Weststrasse / FWB (Bus N)', -34, 78),
     ('Stadtsaal / Obere Bahnhofstrasse (NE underpass)', 94, 96), ('Ausgang Südquartier Ost (Bahnhof Süd)', 61, -72),
     ('Ausgang Südquartier West', -52, -45)],
    nds(('bus-sued-b', 109.8, -120.2)), rt(5761359, 5761360, 5761361, 5761362, 5761461, level=0, uic='8506206'),
    wlw(0, 1204945047, area='yes', ref='12', uic='8506206'), wlw(0, 171512516, ref='A', uic='8573602'),
    wlw(0, 171512518, ref='B', uic='8573602'), wlw(0, 171512515, ref='C', uic='8573602'), wlw(0, 171512514, ref='D', uic='8573602'),
    wlw(0, 171512513, ref='E', uic='8573602'), wlw(0, 171512517, ref='F', uic='8573602'), wlw(0, 762923993, ref='G', uic='8573602'),
    wlw(0, 762923986, ref='H', uic='8573602'), nt(7128789651, 7128789652, wheelchair='yes'), wu('-1;-0.80', 1092557405),
    wd('-0.80;-1', 1092557403), wu('-0.80;0', 1092557401), wl(0, 387097519), nt(3904328218, level='-1;0'), wd('0;-1', 1294814368),
    wu('-1;0', 1294814370), wl(0, 387134901, incline=None), wt(387091066, 387114935, 387134877, wheelchair='yes'),
    wlw(0, 387134884, highway='footway'), nt(9656318583, highway=None), nt(431418759, 12063199796, entrance=None),
    dr(35404156, 387091080, 35404157, 387115633, 1050803927, 1302506300, 1302506301, 1302506298, 302709389),
    fd('0;-1', [3904328175, 3904328185, [82.3, 2.4], [74.2, 2.2], 415315956]),
    tn(-1, [415315956, 10005945876, 3904324154, 10005945881, 10005945874, 4454672262, 10005945875, 3904324120], indoor='yes', layer=-1),
    fu('-1;0', [3904324120, [63.4, -54.0], 12090194451, 2447430219]),
    fw([4718379943, 'bus-sued-b'], [11174626122, [57.5, -45.2], 4454672257], [2048105932, 5267796096, 3904464664, 12091634492, 4454672585]),
    tn(-1, [3904324120, 11174626122], indoor='yes'),
    extent_cut=[[-205, 70, -78, 106], [-205, -128, -126, -48], [-126, -128, 46, -80], [122, 42, 224, 106], [126, -128, 224, -62]],
    area_names=[(70, -10, -1, 'East underpass'), (-48, 17, -1, 'West underpass')])
S('wildegg', 'Wildegg', (8.16407, 47.41671), (47.4112, 8.156, 47.4222, 8.1721), (-175, -185, 50, 58),
    ['8502115', '8572465', '8510763'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms & Bus')},
    [('Bahnhofplatz (main entrance & Bus A-B)', -67.1, -143.5), ('Bahnhofgebäude (station building)', -66.8, -153.0),
     ('Bahnhofstrasse (Platform 1 / Bus)', -41.3, -104.9), ('Talstrasse (NW underpass)', -95.3, -109.7),
     ('Talstrasse (Bus Bahnhof/Talstrasse)', -142.1, -94.3)],
    nds(('bldg-door', -66.8, -153.0), ('bus-platz-u', -58.7, -156.8)), wlw(0, 199006547, ref='1', uic='8502115'),
    wlw(0, 114305467, layer=None, ref='2;3', uic='8502115'), wlw(0, 1452571990, ref='2;3', uic='8502115'),
    wlw(-1, 158756787, 1495477588, 1495477584, 1365399259, 1365399258), wd('0;-1', 28707939), wuw('-1;-0.7', 1495477583),
    wlw('-0.7', 1495477586, 1495477587), wuw('-0.7;0', 1358298937), wu('-0.7;0', 1358298938), wuw('-1;-0.86', 1365399260),
    wuw('-0.86;0', 122955996), wu('-1;0', 158756788, layer=None), wdw('0;-1', 1357209868), wlw(0, 1365399257, layer=None),
    wlw(0, 1358298936, 1495477580, 1495477578, incline=None), wl(0, 1421414234), wlw(0, 1474018085, ref='A', uic='8572465'),
    wlw(0, 1474018086, ref='B', uic='8572465'), wlw(0, 1357209863, ref='A', uic='8510763'), wlw(0, 1239105181, ref='B', uic='8510763'),
    w0(28707938, 1495477579, 1495477582, 1495477585, 1495477589, 1495477590, 1495477591, 1421414235, 1358298932, 1357209867, 702696966,
        1239105182, 1489288459, 1489288460, 1489288461, 122956000, 781864909, 345079535, 726408451), fw([13523055735, 13701247030],
        [11503861279, 1372345286], [13523055737, 12570704903], [13523055736, 1372345286],
        [12570704917, 'bldg-door', 'bus-platz-u', 1801102369], [12561351604, 13651012148], [11510861684, 13651012149]),
    credits=['© swisstopo', 'Amtliche Vermessung Kanton Aargau'],
    extent_cut=[[-175, -55, -75, 58], [-75, -25, -40, 58], [-40, 20, -15, 58]], area_names=[(-70, -125, -1, 'Underpass')],
    skip_edges=[['8502115', 55.7, 117.9, 'track 6: freight siding W1024657938 north of the Aabach bridge, no platform in OSM and no kerb in SBB BehiG data (tracks 1 and 2 only)']])
S('wildpark-hoefli', 'Wildpark-Höfli', (8.53566, 47.29654), (47.292, 8.5292, 47.301, 8.5422), (-76, -48, 40, 64),
    ['8503089'], {-1: (-4.0, 'Underpass'), 0: (0.0, 'Platform')},
    [('Zelgweg (west ramp)', -72.0, 7.1, -0.23), ('Sihltalstrasse (west stairs)', -52.6, 38.0, -0.2),
     ('Sihluferweg / Stirnemannsteg (north-east)', -5.2, 57.6, -0.13)],
    wl(-1, 35781842, highway='footway'), wu('-1;-0.83', 35781843, highway='footway'), wd('-0.48;-0.60', 688565020),
    wd('-0.13;-0.33', 826292405), wl(-1, 1218243852), wl('-0.20', 1218243862, name='Sihltalstrasse'), dr(110954722, 688563190, 1194690819,
        1218243854, 1218243857, 5053165, 5053166, 26526208, 28289619, 28729535, 37211330, 217544145, 826292406, 1104401252, 1194690820,
        1218059828, 1218202975, 1235478270), fw([1265111198, 1265111165, 1265111147, 1265111183], [1265111185, 1265111147]),
    fu('-0.83;-0.60', [1265111213, 6457268950]), fu('-0.60;0', [6457268950, 1265111185]), fu('-0.83;-0.48', [1265111213, 314722200]),
    fu('-0.48;-0.33', [314722200, 290739100]), fd('-0.23;-1', [11088780644, 11088780645, 11288500343], name='Zelgweg'),
    ft(-1, [11288500343, 33980282], name='Zelgweg'), stp('-1;-0.20', [11288500367, 11288500313, 11288500352]),
    layers=LAYERS_3, area_names=[(-41, 29, -1, 'Underpass')])
S('winkel-am-zuerichsee', 'Winkel am Zürichsee', (8.59884, 47.29748), (47.29398, 8.59384, 47.30098, 8.60384), (-112, -162, 68, 172),
    ['8503111', '8507708'], {-3: (-12.1, 'Seestrasse underpass'), -2: (-9.9, 'Seestrasse'), -1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms')},
    [('Seestrasse (east bus stop)', -27.9, -35.6, -2), ('Seestrasse / Winkelstrasse (west bus stop)', -40.0, -32.3, -2),
     ('Islersteig (platform 2)', 30.0, -26.1), ('Bahnweg (platform 2 north)', -22.9, 70.2), ('Platform 2 south path', 50.6, -147.2)],
    wu('-1;-0.66', 129712239), wl(-1, 1299373880, 1246102935, 1246102937), wu('-1;0', 638975737, 638975738),
    wl(0, 1246102938, 1246102936, 815825866, 1299373884, 1299373885, 115548956, 1299373873, 115548950),
    wl('-0.66', 1299373881, 1299373882, 1299373883), wu('-0.66;0', 638975739, 638975740), wu('-1.62;-1', 138640925), wl(-3, 1326222949),
    wd('-3;-2', 1326222950, 1326222948), dr(38978999, 138640926, 115548955, 39208990, 1246102934, 1246102933, 115548957, 38978832, 15242463,
        115548965, 115548967, 8425769, 38978557, 38979439, 140294648, 138640929, 700305007, 813850129, 813850131, 813850132, 813919432),
    stp('-0.66;0', [1305115016, 1305115044], name='Islersteig'), ft('-1.62', [5736259759, 1520221622]),
    ft(-2, [1305115071, 12270666022], name='Islersteig'), fu('-2;-1.62', [12270666022, 5736259759], name='Islersteig'),
    stp('-1.62;-1', [5736259759, 1430498054], name='Islersteig'),
    ft(-2, [1305115071, [-27.9, -35.6]], [12270666017, 469665306, [-40.0, -32.3]], name='Seestrasse'))
S('winterthur', 'Winterthur', (8.7238, 47.5008), (47.497, 8.7175, 47.5045, 8.7305), (-180, -250, 190, 230),
    ['8506000', '8506899', '8588552'],
    {-1: (-5.0, 'Underpasses'), 0: (0.0, 'Street level'), 1: (3.1, 'Level 1'), 2: (6.1, 'Car park'), 3: (12.2, 'Car park, upper deck')},
    [('Bahnhofplatz (station building)', 47, -11), ('Rudolfstrasse (south underpass)', -114, -118),
     ('Rudolfstrasse (north underpass)', -34, 30), ('Bushof (Hauptbahnhof)', 5, -175)],
    level_height=3.1, layers=LAYERS_3, credits=None, area_names=[(5, 25, -1, 'North underpass'), (-50, -100, -1, 'South underpass')])
S('winterthur-hegi', 'Winterthur Hegi', (8.76914, 47.50155), (47.4975, 8.7625, 47.506, 8.776), (-115, -62, 124, 70),
    ['8516218', '8510965'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Platforms')},
    [('St. Gallerstrasse (west crossing)', -8.6, -16.2, -0.18), ('St. Gallerstrasse (east bus stops)', 107.5, 19.9),
     ('Ohrbühlstrasse (north underpass)', 18.3, 59.0, -0.77), ('Ohrbühlstrasse (south underpass)', -3.4, -37.3, -1),
     ('Neuhegi (cycleway west)', -65.4, -8.2)],
    wl(-1, 51723194, highway='footway'), wl(-1, 25489337, 25489338, 25489336), wl(-1, 777270314, highway='footway', oneway=None),
    wl('-0.77', 261777468), wu('-0.77;0', 261777482, highway='footway'), wl(0, 23243995, 23243996, 112317463, 23243997, highway='footway'),
    wl(0, 1244917515, 37378124, 1460017842), wl(0, 1244917516, 51723197, 637106958, 8363272, 51723196, incline=None),
    wu('-1;-0.75', 1244917517), wl('-0.75', 1460017836), wu('-0.75;0', 1460017835), wd('-0.25;0', 51723198),
    wd('-0.25;0', 112460803, highway='footway'), wl('-0.25', 112460802, 1011393174, 261777462), wd('-0.77;-0.25', 1011393176),
    wu('-1;-0.25', 661963756), wu('-0.25;0', 1460017834), wu('-1;-0.45', 1460017839), wl('-0.45', 1460017838),
    wu('-0.45;-0.18', 1460017841), wl('-0.18', 1460017840, 1280167713, 261777463, 1349718505, 1349718506, 1349718507, 1349718508),
    wu('-0.18;0', 1460017837), wu('-1;-0.20', 835336369), wl('-0.20', 1244917518), dr(905006552, 638973738, 695869589, 4249256, 4249768,
        531018261, 753661068, 905006551, 914332610, 914332617, 914332618, 1011393173, 1011393178, 1460019018, 1460019020, 112317393,
        112317435, 804578734, 1419206568, 1419206570, 1460019019), ft(-1, [660139373, 7041569826]),
    fu('-1;-0.77', [7041569826, 660139389, 9331439135, 660139382]), fu('-0.25;-0.18', [11868776924, 6197400425, 2673952758, 2673952760]),
    fu('-0.18;0', [2673952760, 6694686442], [2673952757, 6691387599]),
    ft(None, [6694686442, 6694686443, 6021479029], [6691387599, 6691387598]), fu('-0.20;-0.18', [277744387, 2673952757]),
    extent_cut=[[-115, 22, -25, 70], [-115, -62, -32, -40], [30, -62, 124, -18]], spots=[],
    ground=[[25.2, -5.7, 0], [57.7, -9.2, 0], [107.5, 19.9, 0], [111.6, 7.5, 0]],
    stop_names=[[100.0, 5.5, 'Winterthur Hegi, St. Gallerstr (eastbound)', 'bus'],
        [41.4, -2.2, 'Winterthur Hegi, St. Gallerstr (westbound)', 'bus']])
S('winterthur-seen', 'Winterthur Seen', (8.767275, 47.48689), (47.4842, 8.7621, 47.4906, 8.7715), (-90, -160, 70, 165),
    ['8506002', '8590997'], {-1: (-4.25, 'Underpass'), 0: (0.0, 'Street level')},
    [('Station building (Kanzleistrasse)', -44.7, 38.3), ('East side (stairs to the underpass)', -0.4, 54.9, 0.27),
     ('East side (ramp to platform 2)', 3.5, 14.3)],
    wl(-1, 38349840, incline=None), wu('-1;-0.91', 852425857), wl('-0.91', 849816897), wl('-0.91;0', 638254023),
    wd('-0.91;-0.74', 852425856), wl('-0.74', 237882047), wu('-0.74;0', 116605590), wl('-1;-0.84', 852425860), wl('-0.84', 849816899),
    wl('-0.84;-0.4', 38366887), wl('-0.4', 849816901), wl('-0.4;0.27', 849816903),
    level_height=4.0, extent_cut=[[0, 100, 70, 165]],
    spots=[(0.7, 45.0, 0.95), (17.1, 63.0, 2.35), (41.2, 71.6, 3.25), (-60.0, -60.0, -2.75), (-40.0, -120.0, -2.85), (40.0, -60.0, -0.65)])
S('winterthur-toess', 'Winterthur Töss', (8.70936, 47.48965), (47.4851, 8.7029, 47.4941, 8.7159), (-62, -26, 148, 64),
    ['8506044', '8590920'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platforms'), 1: (3.4, 'Freiestrasse east')},
    [('Stationsstrasse (north bus stop)', -28.5, 55.0), ('Stationsstrasse (station forecourt)', 5.8, 34.6),
     ('Freiestrasse / Querstrasse (south)', 29.0, -15.9, 0.6), ('Freiestrasse / Feldeggstrasse (east bus stop)', 138.8, 2.0, 1)],
    nds(('freiestr_bus_s', 39.1, -14.8)), wl(-1, 73502202), wd('-1;0', 73502107), wu('-1;0.24', 73502083),
    wl('0.24', 1126773541, incline=None), wu('0.24;0.53', 1126773540), wu('0.53;0.60', 73502182),
    wl(0, 1227971841, 4249676, highway='footway'), wl(0, 73502232, 135081948, 135081949, 652916624, 652916625, 652916626, 652916627),
    wu('0.60;1', 218868054), dr(118302642, 4248935, 24772722, 4249778, 934786132, 750218168, 750218169, 750218170, 891558513, 82691382,
        82691387, 4249239, 4249707, 4249864, 4249517, 4249048, 4249305, 82742607, 1089480802, 1089480803, 1089480806, 1089480807,
        1227971838, 1227971848, 4248885, 4249308, 4249476, 4249621, 783282141, 4249083, 4249182, 4248977),
    fw([25426991, 1330704271, 1483901711, 1483901729, 1330704275]),
    wy([25427772, 'freiestr_bus_s', 25427834], [25426993, 13655066826, 25428727], highway='residential', name='Freiestrasse'),
    extent_cut=[[88, 18, 148, 64], [-62, 42, -38, 64], [58, -26, 148, -17], [-62, -26, 20, -18]], spots=[],
    ground=[[-28.5, 55.0, 0], [5.8, 34.6, 0], [39.1, -14.8, 0.6], [138.8, 2.0, 1.0]],
    stop_names=[[-30.8, 56.4, 'Winterthur Töss, Bahnhof (Stationsstrasse north)', 'bus'],
        [39.1, -9.9, 'Winterthur Töss, Bahnhof (Freiestrasse south)', 'bus'],
        [139.2, 1.1, 'Winterthur Töss, Bahnhof (Freiestrasse east)', 'bus']],
    skip_edges=[['8506044', -37.6, 0.0, 'edge 1 lies on unelectrified yard siding way 79581998 with no OSM platform and no SBB BehiG kerb (tracks 2, 3 and 4 only)']])
S('winterthur-wallrueti', 'Winterthur Wallrüti', (8.76086, 47.51704), (47.51354, 8.75586, 47.52054, 8.76586), (-105, -165, 85, 165),
    ['8506038'], {-1: (-3.8, 'Underpass'), 0: (0.0, 'Platform')},
    [('Guggenbühlstrasse / Stofflerenweg (west)', -59.2, -63.5, 0.29), ('Guggenbühlstrasse (north-west)', -96.1, 120.7),
     ('Stofflerenweg / Arvenweg (east underpass)', 75.0, -42.5, -0.45), ('Eibenweg / Arvenweg (east)', 16.3, -51.2)],
    wl(-1, 1340577977), wd('-0.79;0', 116236423), wl('-0.45', 1340577976, 1340577975), wd('-0.45;0', 4264064),
    wl(0, 4264065, 4264066, 4264047), wd('0;0.29', 700158703),
    wl('0.29', 1340574541, 700158698, 1340574540, 1340574543, 700158701, 1340574544, 608630723, 1340574542, 1246782893),
    dr(700158699, 215800009, 720467072, 720585011, 720585012, 800153292, 24956614, 1246782896),
    fd('-0.79;0.29', [6574977586, 6976620767, 11900879502, 11900879501, 11900879500, 12400478837, 12400478838, 12400478839, 12400478840]),
    fd('-1;-0.79', [12400478840, 12400478841, 12400478836]), ft('-0.79', [25586606, 12400478840]),
    fu('-1;-0.45', [12400478835, 12400478842, 7077980591, 7077980590, 7077980589, 7077980588, 7077980587]),
    extent_cut=[[25, -20, 85, 165], [-105, -165, -35, -75]], spots=[(-68.0, -50.0, 1.1), (-69.0, -62.0, 1.1), (-75.0, 35.0, 1.0)])
S('wipkingen', 'Zürich Wipkingen', (8.529, 47.39193), (47.3885, 8.523, 47.3955, 8.535), (-90, -160, 120, 185),
    ['8503015', '8591066'], {-1: (-5.0, 'Underpass'), 0: (0.0, 'Platforms'), 1: (8.3, 'Nordbrücke')},
    [('Dammstrasse (underpass)', -42, -71, -1), ('Nordbrücke (north end)', 46, 157, 1)],
    wl(0, 1441498663, 1441498657, 1449998912, 1449998913), nt(13226489691, level='-1;0'),
    wl(-1, 1441498653, 1441498654, 1441498662, 1449997676, 1441498659), wd('-1;0', 1441498656), wl('-1;0', 1441498660, 1441498655),
    nt(13299292386, 12120602754, level='0;1'), wl(1, 1449998911, 1308851333), wl('0;1', 361496054, 1308851332),
    level_height=4.0, layers=LAYERS_3, extent_cut=[[-90, -160, -63, -100], [-90, 118, 30, 185]], area_names=[(-28, -77, -1, 'Underpass')],
    spots=[(-83, -157, -11.9), (-71, -133, -9.9), (-42, -71, -5.1), (-37, -62, -4.3), (-9, 6, -0.1), (5, 45, 1.0), (19, 87, 2.4),
        (12, 126, 5.2), (7, 125, 5.1), (-44, 147, 4.0), (12, 173, 7.3), (37, 161, 8.0), (44, 176, 7.8), (82, 140, 7.4), (76, 109, 6.3),
        (15, 114, 4.4), (23, 112, 2.2), (30, 109, 1.7), (60, -60, 4.1), (30, -80, 3.4), (80, 0, 5.3), (100, 60, 5.9), (-60, -20, -1.9),
        (-80, -50, -2.8)])
S('wohlen-ag', 'Wohlen AG', (8.2704, 47.34812), (47.3435, 8.263, 47.3535, 8.2775), (-152, -124, 84, 194),
    ['8502213', '8502889'], {-1: (-4.1, 'Underpasses'), 0: (0.0, 'Platforms & Bus Terminal')},
    [('Bahnhofplatz (station building)', -21.0, 36.0), ('Bushof (bays A–L & NW lift)', -100.0, 112.0),
     ('AVA Bahnhof (tracks 11/12)', -11.3, 32.9), ('Untere Farnbühlstrasse (SW underpass)', -63.9, -9.0)],
    wlw(0, 95383706, uic='8502213'), rt(17590259, level=0, ref='11', train='yes', uic='8502213', wheelchair='yes'),
    wlw(0, 206094942, ref='12', train='yes', uic='8502213'),
    wt({'area': 'yes', 'disused:railway': None, 'highway': 'pedestrian', 'level': '0', 'public_transport': None, 'ref': None, 'wheelchair': 'yes'},
        206094938, 206094944), wlw(0, 1025339327, 1025339328, 1025339329, 1025339330, 1025339331, 1025339332, 1025339333, 1025339334,
        1025339335, 1025339336, 1025339337, uic='8502889'), wu('-1;0', 95383717, 638252388, 638252387, 651567042),
    wuw('-1;0', 95383698, 638252386), nt(11835286733, level='-1;0', wheelchair='yes'), wlw(0, 1496246816, incline=None), w0(95383707,
        95383712, 95383714, 641917776, 641917778, 641917779, 651567043, 666605693, 782464899, 1174835011, 1274655691, 1448448344,
        1448448346, 1496246815, 1124787963, 1025339338, 1025339339, 1025339340, 1025339341, 1025339342, 1025339343, 1025339344, 1025339345,
        1025339346, 1025339347, 1025339348, 767836442, 907461812, 984068387), dr(781771243, 94942652, 1274655690, 651567040, 984071670,
        651567041, 1274653399, 1025328370, 1025328373, 767836449, 94942656, 1124787964, 1411437687),
    fw([1106075223, 2160938452], [11835266809, 11835286733]), fd('0;-1',
        [11835266811, 1106075225, 6598929103, 2160905438, 6598929104, 6598929105, 1106075312, 11835266810, 6015567335],
        [6109702980, 9099001729, 6109702981]), tn(-1, [6015567335, 1106075346, 6015567331, 6015567333], layer=-1),
    tn(-1, [6109702981, 6109702982, 11835286733], indoor='yes', layer=-1),
    extent_cut=[[-152, -124, -45, -25], [20, 62, 84, 194]],
    area_names=[(-28, -4, -1, 'Central underpass'), (-120, 115, -1, 'Bushof underpass')])
S('wollishofen', 'Zürich Wollishofen', (8.53371, 47.34823), (47.3462, 8.5314, 47.3496, 8.5358), (-130, -175, 110, 100),
    ['8503009', '8502495', '8591080', '8591081'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Street level')},
    [('Seestrasse side (bus stops Bahnhof)', -20, -60), ('Mythenquai (bus stops Bhf/Werft)', 45, -40)],
    wl(-1, 1172017970), wl('-1;-0.2', 11563182, 741279506, 426519640), wl('-0.2', 1172017971, 1172017968, 1172017969),
    wl('-0.2;0', 111594614), wl('0;-0.7', 1172017977, 1447718263), wl('-0.7', 1172017976), wl('-1;-0.7', 1172017975),
    level_height=4.0, layers=LAYERS_3, area_names=[(20, -50, -1, 'Underpass')],
    stop_names=[[-92, -97, 'Zürich Wollishofen, Bhf/Staubstrasse (bus, Staubstrasse)', 'bus']])
S('worblaufen', 'Worblaufen', (7.45768, 46.97881), (46.9735, 7.45, 46.9845, 7.4655), (-95, -96, 114, 134),
    ['8508054', '8576983', '8589542'], {-1: (-4.2, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz / Platform 1 lift', -23.7, 60.9), ('Alte Tiefenaustrasse (north ramp)', -2.7, 93.2),
     ('Tiefenaustrasse (Bus C & D)', -47.7, 122.1), ('Worblaufenstrasse East (Bus A & B)', 82.3, 0.6, -1.26),
     ('Worblaufenstrasse West (underpass)', -90.0, 128.3, -1)],
    nds(('up-lift1', -18.5, 54.4), ('bus-c-1', -62.9, 103.5), ('bus-c-2', -63.4, 109.5), ('bus-d-n', -47.0, 79.0), ('bus-b-w', 57.5, -1.7)),
    wlw(0, 137976070, ref='1', train='yes', uic='8508054'), rt(3997404, level=0, ref='2;3', train='yes', uic='8508054', wheelchair='yes'),
    rt(3997405, level=0, ref='4;5', train='yes', uic='8508054', wheelchair='yes'),
    rt(3997406, level=0, ref='6', train='yes', uic='8508054', wheelchair='yes'),
    wlw(-1, 766524048, 766524045, 766524046, 766524047, 1033617574, 300628856, 300628876, indoor='yes', tunnel='yes'),
    wlw('-1;0', 300628881, 740513467), nt(13174254133, highway='elevator', level='-1;0', wheelchair='yes'), wlw(-1, 1433431509, 738183650),
    w0(1433431510, 300628858, 766524042, 1433431508, 740513466, 740513469, 740513470, 740513473, 740513474, 300628862, 27116563, 766524049,
        249190307, 1218606001, 1218606002), wlw(0, 300628855, incline=None), wl(0, 739639421),
    wu('-1;0', 740513471, 300628860, 300628854, 339306418), wu('-1;-0.46', 300628873), wu('-0.46;0', 300628867, 1239921394),
    wuw('-1;-0.82', 157381696), wuw('-0.82;0', 300628853, layer=None), wlw(-1, 738183645, layer=None, name='Worblaufenstrasse'),
    nt(6367957554, bus='yes', ref='B', uic='8576983', wheelchair='yes'), nt(957492737, bus='yes', ref='A', uic='8576983', wheelchair='yes'),
    wt(82237603, 739625578, 739629649, 739629650, name='Worblaufenstrasse', wheelchair='yes'), wlw(0, 37012315, highway='footway'),
    wlw(0, 1021982638, highway='footway', name='Bahnhofplatz'), dr(766524044, 738183649, 738183646, 738183647, 738183648, 1218606003,
        1218606004, 339878149, 300628847, 895254201, 339306146, 25840117, 739435653, 766551136, 33727359, 766551137, 82314463, 46717612,
        82237604, 766542067, 33727358, 766542065, 766542064, 158442789, 38902881, 437418009, 249192027, 388876180, 739433436, 340142203,
        340142204, 340142205, 340142206, 653516107, 363164985, 363164987, 363164990, 339877649, 700348585, 33095071, 610535572, 624479219,
        230500492, 610637278, 435324669, 435324670), tn(-1,
        [7159089968, 9522661243, 7159089967, 'up-lift1', 7159089965, 7159089966, 824169324], ['up-lift1', 6932988740], indoor='yes',
        layer=-1), wy(['bus-c-1', 'bus-c-2'], bus='yes', highway='platform', level=0, local_ref='C', name='Worblaufen, Bahnhofplatz',
        pt='platform', ref='C', uic='8589542'), ft(0, [3464918115, 'bus-c-1', 'bus-c-2', 6911937884], name='Tiefenaustrasse'),
    wy(['bus-d-n', 824172315], bus='yes', highway='platform', level=0, local_ref='D', name='Worblaufen, Bahnhofplatz', pt='platform',
        ref='D', uic='8589542'), ft(0, [3920602176, 'bus-d-n'], [824172315, 6932988753], name='Bahnhofplatz'),
    ft(None, [280145345, 'bus-b-w', 6367957554, 6925231129], [12161604022, 957492737, 12161604016], name='Worblaufenstrasse'),
    layers=None, modes_from_osm=True, extent_cut=[[-95, -96, -38, 38], [32, -96, 114, -32], [62, 34, 114, 134], [-30, 102, 62, 134]],
    area_names=[(15.0, 41.0, -1, 'Underpass'), (-28.0, 74.0, 0, 'Bahnhofplatz')],
    spots=[(50.9, 20.5, -4.4), (64.7, 0.6, -6.2), (82.3, 0.6, -5.6), (101.9, -21.7, -4.7)])
S('yverdon', 'Yverdon-les-Bains', (6.64055, 46.78169), (46.7765, 6.633, 46.787, 6.6495), (-205, -135, 225, 115),
    ['8504200', '8504774'], {-1: (-4.0, 'Underpasses'), 0: (0.0, 'Platforms & Place de la Gare')},
    [('Place de la Gare (station building)', 20, -30), ('Place de la Gare (Bus A–D)', -52, -38), ('Rue de la Gare (Bus E/R)', 22, -88),
     ('Avenue de Grandson / West underpass (north)', -135, 86), ('TRAVYS (platforms 13/14)', -85, 8)],
    nds(('eup-s-bot', 60.0, -29.8)), rt(17457339, level=0, wheelchair='yes'), wl(0, 34223522, 34223526),
    wl(0, 1096185196, area='yes', uic='8504774'), wl(0, 1096185195, 1096185194, 1096185200, uic='8504774'), wlw(-1, 33827503, 1341457151),
    wuw('-1;0', 508167109, 1087762766), wd('-1;0', 636776520, 636760875), wd('-0.5;0', 636776526), wl(-1, 636760876),
    wu('-1;0', 35029160, 508167110), wlw(-1, 349874449, tunnel='yes'), wdw('-1;-0.5', 1223474010), wdw('-0.5;0', 1223474012),
    dr(636776525, 1095709867, 1095709871, 701102946), fd('-0.5;0', [6004349570, 10038579007, 6004349571, 6004349574]),
    fd('-1;-0.5', [6004349574, 6004349572, 'eup-s-bot', 387500394]),
    extent_cut=[[-205, -135, -100, -45], [60, -135, 225, -80], [-205, -135, 225, -112], [-90, 65, 225, 115], [10, 35, 225, 65],
        [120, -15, 225, 35]],
    area_names=[(12, -2, -1, 'Central underpass'), (63, -20, -1, 'East underpass'), (-138, 74, -1, 'West underpass')])
S('ziegelbruecke', 'Ziegelbrücke', (9.05998, 47.13668), (47.1325, 9.0525, 47.1415, 9.068), (-196, -166, 178, 160),
    ['8503225', '8595640', '8573874'], {-1: (-4.4, 'Underpass'), 0: (0.0, 'Street level')},
    [('Ziegelbrückstrasse (station building)', -21, -53), ('Bahnhof Süd (bus terminal)', -53, -25),
     ('Bahnhof Nord (Bahnhofstrasse)', 10, 44), ('Linthkanal footbridge (south)', -64, -101)],
    wl(0, 159990991, 159990992, 159990994, area='yes', uic='8503225'), wl(0, 1565293228, 1565293229, 1565293230, 1565293231, 1565293232,
        1565293233, 641909435, 641909437, 641909439, 641909441, 641909442, 641909444, 52113109), wl(-1, 52110841),
    wl('-1;0', 52110852, 159997159, 159997163, 159997167), wuw('-1;0', 160107399, 160107403, 160107405), wdw('0;-1', 52110855),
    w0(157843311, 200180693, 200180692, 200180694, 157828477), dr(157843317, 965000816, 1201211471, 1565294710, 1565294714, 1565294715),
    fu('-1;0', [664067076, 1700881446]), fw([1700881446, 1718420634, 1700881447], [664067116, 1700765876], [1700765881, 664067113]),
    ft(0, [1700881447, 2101764330, 2101764332, 2101764334], name='Bahnhof Süd'),
    extent_cut=[[25, 55, 178, 160], [-20, 88, 25, 160], [-196, -166, -72, -32], [-72, -166, 45, -108]],
    area_names=[(0, -8, -1, 'Underpass')])
S('zofingen', 'Zofingen', (7.94282, 47.28824), (47.2825, 7.935, 47.2935, 7.951), (-95, -252, 175, 180),
    ['8502001', '8572745', '8505231', '8507243'],
    {-2: (-5.0, 'Main underpass'), -1: (-3.8, 'North & South underpasses'), 0: (0.0, 'Street level & Platforms')},
    [('Bahnhofplatz (station building)', 52, -26), ('Bus terminal (Bays A–L)', 110, -135), ('Bahnhofstrasse (Altstadt stairs)', 88, 2),
     ('Henzmannstrasse (west underpass)', -53, 2, -1), ('Brühlweg (west footbridge)', -61, 27, -0.5),
     ('Untere Grabenstrasse (South underpass)', 140, -206), ('South underpass (west exit)', 76, -241, -1)],
    nds(('bus-uf-e', -57.0, 12.6), ('bus-uf-w', -63.0, 10.6)), wlw(0, 195098190, 43482270, 1570904673, area='yes', uic='8502001'),
    wlw(0, 785118598, local_ref='A;B', ref='A;B', uic='8572745'), wlw(0, 785118599, local_ref='C;D;E', ref='C;D;E', uic='8572745'),
    wlw(0, 785118596, local_ref='F;G;H', ref='F;G;H', uic='8572745'), wlw(0, 785118597, local_ref='J;K;L', ref='J;K;L', uic='8572745'),
    wlw(0, 785946588, uic='8505231'), wlw(0, 1312937415, 1312937434, highway='footway'), wlw(0, 1312937436, incline=None),
    nt(12152886627, level='-2;0', wheelchair='yes'),
    wlw(-2, 420462817, 1312937411, 1312937410, 420475704, 1312937512, 1312937465, tunnel='yes'), wd('0;-2', 420475703),
    wdw('0;-2', 1312937413), wu('-2;0', 420475705), wl('-0.55', 1323148289), wd('0;-0.55', 1323148285), wu('-0.55;0', 1323148286),
    w0(1323148288), wlw(-1, 210214926, tunnel='yes'), wl(-1, 1312937424, tunnel='yes'),
    wd('0;-1', 420475702, 210215453, 82324480, 235799683), wlw(-1, 1312937539, 1312937548, 1312937429, 1312937431, 1312937427, 1312937419,
        1312937428, 43482271, 1312937402, 1312937460, 1312937456, 1312937403, 1312937401, 1312937400, 1312937451, 1312937476, 1312937450),
    wu('-1;0', 210213773), wdw('0;-1', 1312937549, 420475718), wuw('-1;-0.5', 34229298), wlw('-0.5', 34229299, layer=None),
    wlw('-0.5', 1312937538), wdw('0;-0.55', 1312937457), wd('-0.55;-1', 420475717), wuw('-1;-0.26', 43482279), dr(1312937500, 1312937511,
        1312937532, 1312937535, 1312937412, 1312937466, 1312937455, 1312937469, 1312937430, 210190138, 82029529, 43482272, 1312937458),
    fw([12243907291, 7347101286], [12152886948, 12152886947]), stp('-2;-0.55', [12152886938, 12152886953, 12152886952], covered='yes'),
    tn('-2;0', [12152887039, 12152886948], incline='up', wheelchair='no'), ft(-1, [12152886643, 'bus-uf-e'], name='Henzmannstrasse'),
    wy(['bus-uf-e', 'bus-uf-w'], bus='yes', highway='platform', level=-1, name='Bahnhofunterführung', pt='platform', uic='8507243'),
    fu('-1;0', [548915372, 12152886720, 2055859599], covered='yes'),
    extent_cut=[[95, 25, 175, 180], [48, 65, 95, 180], [-95, -252, 40, -155], [-95, -155, -25, -40], [168, -252, 175, -160]],
    area_names=[(45, -35, -2, 'Main underpass'), (-12, 3, -1, 'North underpass'), (115, -222, -1, 'South underpass')])
S('zollikofen', 'Zollikofen', (7.46278, 47.00145), (46.999, 7.458, 47.004, 7.468), (-110, -160, 90, 110),
    ['8504410', '8571392'], {0: (0.0, 'Street level'), 2: (7.2, 'Footbridge')},
    [('Bernstrasse (bus stop)', -26, -13), ('West side (footbridge)', -80, -44, 2), ('East side (footbridge)', 11, -72)],
    wt(776667472, local_ref='A;C;D'),
    level_height=3.6, layers=LAYERS_3, credits=None, extent_cut=[[-40, 48, 12, 110]],
    spots=[(-80, -44, 7.1), (11, -72, 5.2), (20, -80, 5.2), (-21, 48, 0.0)])
S('zollikon', 'Zollikon', (8.56952, 47.33732), (47.334, 8.5645, 47.3408, 8.5748), (-68, -155, 70, 158),
    ['8503100', '8576184'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Street level'), 1: (4.1, 'Bahnhofstrasse (south)')},
    [('Bahnhofstrasse (bus stops)', 25.2, 26.7), ('Station forecourt (middle underpass)', 16.6, 26.4, -0.15),
     ('Annastrasse (lake side, west underpass)', 19.8, -68.6, -1), ('Bahnhofstrasse (south, 30 steps)', 46.1, -15.7, 1)],
    wl(-1, 803279742, 70521550, 70521549), wu('-1;0', 1436117813), wd('-1;-0.15', 803279746), wd('-1;1', 736757662),
    wl('-0.83', 803279747, 70521992), wu('-0.83;0', 70521994, 70522000), wu('-0.83;-0.15', 70521993), wd('-0.83;-0.15', 70521999),
    wl('-0.15', 946785306, 70659711, highway='unclassified'), wl('-0.15', 803279758, highway='footway'),
    wu('-0.15;0', 803279759, highway='footway'), wl('-0.15', 803279760, 803279762, 136109359, 803279756, 136109646),
    wl(0, 803279751, 210551679, 687779786, 88818214), wd('-0.15;0', 803279755), wl('0.29', 70521997), wd('-0.15;0.29', 803279749),
    wl(1, 1324450122), wd('-0.15;1', 136109645), wl(0, 1120779650, highway='platform'), wd('0;1', 687779787),
    dr(803279761, 1324450123, 379761059, 50801482, 50801481, 803279764, 49509710, 108005079, 803279750), ft(1, [6897920981, 7514008715]),
    fd('0.29;1', [7514008715, 12255863783, 12255863780, 12255863781, 7513993970]), fd('0;0.29', [7513993970, 7513993952]),
    extent_cut=[[38, 40, 70, 158], [55, -155, 70, 40], [-68, 125, -20, 158]],
    stop_names=[[28.7, 39.8, 'Zollikon, Bahnhof (towards north-west)', 'bus'],
        [27.2, 27.6, 'Zollikon, Bahnhof (south bay, towards south-east)', 'bus'],
        [-5.3, 92.9, 'Zollikon, Bahnhof (north bay, towards south-east)', 'bus']])
S('zug', 'Zug', (8.515696, 47.174757), (47.1705, 8.5095, 47.179, 8.522), (-195, -275, 108, 255),
    ['8502204', '8587514', '8510976', '8502781', '8588622', '8502280'],
    {-1: (-3.4, 'Lower passages'), 0: (0.0, 'Street level'), 1: (4.7, 'Platforms')},
    [('Bahnhofplatz (main hall)', -40.5, -164.9), ('Baarerstrasse (east / Metalli)', 22.5, -158.1),
     ('Albisstrasse / Dammstrasse (west)', -79.4, -116.0), ('North underpass (west / Landis & Gyr)', -44.9, -25.9, -0.47),
     ('North underpass (east)', 41.8, -30.7, -0.47)],
    nds(('nup_s12', 22.0, -2.04), ('nup_s34', 6.73, -0.14), ('nup_s56', -9.25, 0.45)), wl(1, 34349749, 379720064, 379720065, 379720074),
    nt(12157691824, highway=None),
    wl('0;1', 379720058, 379720059, 31818765, 379727068, 379727071, 31818744, 379715071, 379736072, 379736073, 379736074),
    wl(0, 31818647, 30764103, 379736075, 379736069, 379736078, 379736070, 379736081, 34350833, 700158647, 700158646, 379751881),
    wu('0;0.5', 379723301), wl('0.5', 379723299), wu('0.5;1', 379723300), wu('0;0.53', 379736067), wu('0.36;0.51', 379709505),
    wu('0.36;0.40', 379709511), wl('0.34', 379709508), wu('0.45;0.62', 379709514), wl('0.62', 379709506), wu('0;0.43', 678072323),
    wl('0.43', 700158648), wu('0;0.45', 678072324), wd('0.34;1', 31818627), wu('0.62;1', 379709510, 379709513), wu('0.40;1', 85329939),
    wu('0;1', 379751873), wu('0.51;1', 379709512), wu('-1;0', 379747825, highway='footway'), wl(0, 379747812, highway='footway'),
    wu('-1;0', 379747823, 379747833), wl('-0.47', 379747847, 379747848, 379747839, 379753847, 379747845, 379747840, 379747819, 379747815,
        737527145, 700127966, 1343732300, 1343732301, 379747811), wu('-0.47;1', 379747821), wu('-0.47;0.33', 379753846),
    wl('0.33', 379753845), wu('0.33;1', 379753848), wu('-1;-0.47', 34349740, 1311739996), wd('-1;0', 379747828), wu('-1;-0.18', 1083557556),
    wl('-0.59', 1532203826, 133331972, 379751879, 379751875), wu('-0.59;1', 379751874, 379751878),
    dr(379720071, 328318381, 700158649, 29898669, 379747836, 379747835, 379747820, 379747838, 379747814, 379747818),
    ft(1, [3830475995, 3830475986, 3830476002]), stp('0;0.53', [3830648591, 3830648587], step_count='9'),
    stp('0.53;1', [3830648587, 3351424706], step_count='14'), fw([6574973576, 6574973569], [6574973570, 6574973571],
        [6578604151, 13360393457], [14252006461, 3862446806], [6578604154, 3830775922], [6578604155, 12705451221]),
    fu('0;0.43', [6574973569, 6574973575]),
    fd('0.36;0.43', [6574973575, 6574973577, 6574973578, 6574973579, 6574973580, 6574973582, 6574973581, 3830364180]),
    fd('0;0.36', [3830364180, 6574957958, 6574957957, 6574957956, 6574957955, 6574957954, 6574957953, 356263535]),
    fu('0;0.34', [356263535, 6574957952, 6574957951, 6574957950, 6574957949, 6574957948, 6574973561]),
    fu('0.34;0.45', [6574973561, 6574957947, 6574957946, 6574957945, 6574973574, 6574973573, 6574973572, 3830364174]),
    fd('0;0.45', [3830364174, 6574973570]),
    tn('-0.47', [3830777564, 'nup_s12'], [3830777565, 'nup_s34'], [3830777573, 'nup_s56'], layer=-1),
    stp('-0.47;1', ['nup_s12', 3830777580], ['nup_s34', 3830777583], ['nup_s56', 3830777589], step_count='36'),
    level_height=4.0, extend_platforms=['7'],
    area_names=[(-32, -138, 0, 'Main hall (Unterführung Bahnhof)'), (-10, -80, 0, 'Middle underpass'), (0, -18, -0.47, 'North underpass'),
        (73, -164, -1, 'Metalli Passage')],
    spots=[(22.5, -158.1, 0.6), (60.1, -224.1, 0.6), (69.2, -172.1, 0.7), (89.6, -140.1, 0.7), (77.5, -195.3, 0.7), (28.0, -95.0, 1.0),
        (-87.5, -119.1, -0.4), (-50.0, -63.0, -0.1), (-77.6, -1.9, -0.8), (-150.3, -110.2, -1.5), (-170.3, -212.6, -2.0),
        (-178.2, -188.2, -2.1)])
S('zurich', 'Zürich HB', (8.5375, 47.378), (47.3748, 8.5322, 47.3808, 8.543), (-340, -280, 380, 240),
    ['8503000', '8503088', '8587348', '8587349', '8591067', '8591368', '8591367'],
    {-5: (-16.3, 'Löwenstrasse'), -4: (-14.5, 'Museumstrasse'), -3: (-11.6, 'Zürich HB SZU'), -2: (-8.3, 'Passages'),
     -1: (-5.8, 'ShopVille'), 0: (0.0, 'Street level')},
    [('Bahnhofplatz', 194, -75)],
    zurich_szu_edits(),
    level_height=4.0, layers=LAYERS_3, credits=['Sihltal Zürich Uetliberg Bahn SZU AG'],
    opens={'note': 'Aufgang Sihl stairs closed through 22 December 2026. Both escalators are open.'},
    level_map={'-2.5': '-3', '-3': '-4', '-4': '-5'},
    notices=[{'text': 'Tracks 21/22: the Sihl stairs are closed through 22 December. Both escalators are open.', 'until': '2026-12-23'}],
    access_labels=['Aufgang Sihl', 'Aufgang Mitte', 'Aufgang Limmat'], label_edges=['21', '22'], platform_heights={'-3': 0.55},
    sbb_sections={'Zurich HB Lowenstrasse': -5, 'Zurich HB Museumstrasse': -4})
S('zweisimmen', 'Zweisimmen', (7.37497, 46.55306), (46.5475, 7.3675, 46.559, 7.3825), (-42, -116, 70, 160),
    ['8507290', '8504334', '8577031'], {-1: (-4.1, 'Underpass'), 0: (0.0, 'Platforms & Bahnhofplatz')},
    [('Bahnhofplatz / Station building (west)', -12.0, 56.0), ('Bahnhofstrasse (west underpass ramp)', -33.2, 47.8),
     ('Allmendstrasse (north / Bus Bahnhof)', -5.7, 79.2), ('Schulstrasse (east underpass / Bus Bahnhof Ost)', 59.4, 37.1, -0.31)],
    wlw(0, 1462441537, area='yes', ref='3;4', train='yes', uic='8507290'), wlw(0, 154217573, ref='5;6', train='yes', uic='8507290'),
    rt(9044426, level=0, ref='7;8;12', train='yes', uic='8507290', wheelchair='yes'), wu('-1;-0.5', 466430471, step_count='12'),
    wu('-0.5;0', 466430472, 655225380, step_count='12'), wu('-1;0', 200985396, layer=None, step_count='24'),
    w0(400545218, 466430469, 466430470, 466430473, 1310597993, 1462441538, 23945198, 1518647707, 1518647708, 23945043),
    wt(466430476, wheelchair='yes'), nt(983973609, highway=None, pt=None, uic=None), dr(23945283, 959781380, 200985398, 466430475,
        1428408647, 23945329, 1112528304, 24282681, 1462441545, 1462441546, 24318034, 23945324, 23945500, 400471234, 23945505, 290973372,
        290973380, 23906134), tn(-1, [259567216, 2109383235, 2109383234, 4612277416], indoor='yes', layer=-1),
    tn('-1;0', [4612277416, 10178561425, 10178561424, 10178561423, 259567237, 12132018456], incline='up', indoor='yes'),
    ft(0, [12132018456, 259651784], [13414439675, 13414439680], [13414439673, 13414439679], covered='yes'),
    fu('-1;0', [2109383234, 2109383240, 10178561422, 10178561427, 2109383241, 10178561421, 10178561426, 2109383236]),
    fu('-1;-0.37', [259567216, 4612277424, 4612277423, 4029996969], covered='yes'),
    ft(None, [13414511406, 13414511405, 13414511404, 6095988529, 2348125938], name='Schulstrasse'),
    ft(0, [4612277408, [-2.0, 77.6], 259105917], [4612277409, 259105914], name='Bahnhofplatz'),
    modes_from_osm=True, extent_cut=[[-42, 82, -12, 160], [40, 56, 70, 160], [42, -116, 70, -12], [-42, -116, -24, 18]],
    area_names=[(10.0, 29.0, -1, 'Underpass'), (-11.0, 60.0, 0, 'Bahnhofplatz')], spots=[(60.0, 20.0, -1.5)])


WALK_HIGHWAYS = {'footway', 'path', 'pedestrian', 'steps', 'corridor', 'living_street', 'track', 'residential', 'unclassified'}
ROAD_HIGHWAYS = {'residential', 'unclassified', 'living_street', 'track'}
NO_ACCESS = {'no', 'private', 'customers', 'delivery', 'permit', 'agricultural', 'forestry', 'military'}
LIFECYCLE = ('construction', 'proposed', 'planned', 'razed', 'disused', 'abandoned', 'demolished', 'removed', 'was',
             'destroyed', 'dismantled')
LIFECYCLE_KEYS = ('highway', 'railway', 'building', 'building:part', 'indoor', 'public_transport', 'shop', 'amenity')
MODES = {'t': 'train', 'm': 'tram', 'b': 'bus', 's': 'boat', 'c': 'cable'}
RAILWAYS = ('rail', 'narrow_gauge', 'tram', 'light_rail')
SNAP_LEVEL, SPANNER, STAIR_SLOPE = 0.15, 1.2, 0.55
RAMP_MAX_MAPPED, RAMP_MAX_INFERRED, STEP_RISE, STEEPEST_PATH = 0.16, 0.12, 0.17, 0.35
LIFT_LINK, ISLAND_LINK, STOP_SEARCH = 9.0, 30.0, 45.0
PREFIX = re.compile(r'^(gleis|gl\.|kante|quai|voie|binario|steg|perron)\s+', re.I)


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def near_border(bbox):
    s, w, n, e = bbox
    return not (45.86 < s and n < 47.76 and 6.02 < w and e < 10.43)


def fetch_osm(stations, refresh=False, pbf=None):
    out, todo = {}, {}
    for key, cfg in stations.items():
        cache = os.path.join(CACHE_DIR, f'{key}.osm.json')
        if os.path.exists(cache) and not refresh:
            out[key] = json.load(open(cache, encoding='utf-8'))
        else:
            todo[key] = cfg['bbox']
    if todo:
        import osm_pbf
        got = osm_pbf.box_geom(todo, pbf, around=any(near_border(b) for b in todo.values()))
        os.makedirs(CACHE_DIR, exist_ok=True)
        for key, data in got.items():
            if not data['elements']:
                raise SystemExit(f'{key}: nothing in its box in the extract')
            with open(os.path.join(CACHE_DIR, f'{key}.osm.json'), 'w', encoding='utf-8') as f:
                json.dump(data, f, ensure_ascii=False, separators=(',', ':'))
            out[key] = data
    return out


def load_platforms():
    text = open(PLATFORMS_JS, encoding='utf-8').read()
    return json.JSONDecoder().raw_decode(text, text.index('{'))[0]


def key_of(ref):
    s = PREFIX.sub('', str(ref).strip()).upper()
    m = re.match(r'\d+', s)
    return m.group(0) if m else re.sub(r'[^0-9A-Z]', '', s)


def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def line_len(pts):
    return sum(dist(pts[i], pts[i + 1]) for i in range(len(pts) - 1))


def simplify_idx(pts, tol):
    keep, stack = [0, len(pts) - 1], [(0, len(pts) - 1)]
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


def rename_levels(tags, renames):
    return ';'.join(renames.get(l.strip(), l.strip()) for l in tags['level'].split(';'))


def parse_levels(tags):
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
    lv = parse_levels({'level': v})
    return ';'.join(f'{l + d:g}' for l in lv) if lv else v


def num(v, default=None):
    try:
        return float(re.match(r'\s*-?\d+(?:[.,]\d+)?', str(v)).group(0).replace(',', '.'))
    except (AttributeError, ValueError):
        return default


def in_future(v):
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
    v = str(v).strip()
    m = re.match(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$', v)
    return f'{int(m.group(3)):04d}-{int(m.group(2)):02d}-{int(m.group(1)):02d}' if m else (v if re.match(r'^\d{4}-\d{2}-\d{2}$', v) else '')


def is_dead(tags):
    if any(k in tags for k in ('highway', 'railway', 'public_transport', 'indoor')) and (
            in_future(tags.get('opening_date', '')) or in_future(tags.get('start_date', ''))):
        return True
    for k, v in tags.items():
        head, _, tail = k.partition(':')
        if (head in LIFECYCLE and (not tail or tail in LIFECYCLE_KEYS)) or (k in LIFECYCLE_KEYS and v in LIFECYCLE):
            return True
    return False


def no_entry(tags):
    foot = tags.get('foot')
    return False if foot in ('yes', 'designated', 'permissive') else (
        foot in NO_ACCESS or foot == 'use_sidepath' or tags.get('access') in NO_ACCESS)


def clean_polys(geom, min_area=0.5):
    if geom is None or geom.is_empty:
        return []
    if not geom.is_valid:
        geom = shapely.make_valid(geom)
    out = []
    for g in getattr(geom, 'geoms', [geom]):
        if isinstance(g, MultiPolygon) or g.geom_type == 'GeometryCollection':
            out += clean_polys(g, min_area)
        elif isinstance(g, Polygon) and g.area >= min_area:
            out.append(g)
    return out


def tidy(poly, tol=0.2):
    return [shapely.geometry.polygon.orient(
        Polygon(p.exterior, [h for h in p.interiors if Polygon(h).area >= 0.3]), 1.0)
        for p in clean_polys(poly.simplify(tol, preserve_topology=True))]


def island_sides(poly, end=1.0):
    r = list(poly.minimum_rotated_rectangle.exterior.coords)[:4]
    short = sorted((LineString([r[i], r[(i + 1) % 4]]) for i in range(4)), key=lambda l: l.length)[:2]
    return poly.exterior.difference(unary_union([l.buffer(end, cap_style=2) for l in short]))


def ring_xy(ring):
    return [[round(x, 2), round(y, 2)] for x, y in list(ring.coords)[:-1]]


def _lvl(v):
    return int(v) if float(v).is_integer() else round(v, 2)


def _poly_item(q, **kw):
    item = {**kw, 'ring': ring_xy(q.exterior)}
    if q.interiors:
        item['holes'] = [ring_xy(h) for h in q.interiors]
    return item


def _snap_in(poly, pt, inset=-0.8):
    inner = poly.buffer(inset)
    return nearest_points(poly.representative_point() if inner.is_empty and inset == -0.8 else (poly if inner.is_empty else inner), pt)[0]


def _interp_tab(val, tab, slope, idx):
    o = 1 - idx
    if val <= tab[0][idx]:
        return tab[0][o] + (val - tab[0][idx]) * slope
    if val >= tab[-1][idx]:
        return tab[-1][o] + (val - tab[-1][idx]) * slope
    for p0, p1 in zip(tab, tab[1:]):
        if p0[idx] <= val <= p1[idx]:
            return p0[o] + (p1[o] - p0[o]) * (val - p0[idx]) / (p1[idx] - p0[idx])


class _DSU:
    def __init__(self, n=None):
        self.p = list(range(n)) if n is not None else {}

    def find(self, a):
        p = self.p
        if isinstance(p, list):
            while p[a] != a:
                p[a] = p[p[a]]
                a = p[a]
            return a
        while p.get(a, a) != a:
            p[a] = p.get(p[a], p[a])
            a = p[a]
        return a

    def union(self, a, b):
        a, b = self.find(a), self.find(b)
        if a != b:
            self.p[b] = a


class Builder:
    def __init__(self, key, cfg, osm, platforms, data_dir=None):
        self.key, self.cfg = key, cfg
        self.data_dir = os.path.join(data_dir or DATA_DIR, key)
        self.credits = list(cfg.get('credits', []))
        self.today = datetime.date.today().isoformat()
        self.lon0, self.lat0 = cfg['origin']
        self.kx, self.ky = 111320 * math.cos(math.radians(self.lat0)), 110540
        self.osm, self.platforms = osm, platforms
        self.extent = box(*cfg['extent'])
        for cut in cfg.get('extent_cut', []):
            self.extent = self.extent.difference(box(*cut))
        self.notes = defaultdict(list)
        self.ztab = sorted((float(l), float(z)) for l, (z, _) in cfg['levels'].items())
        self.h = cfg.get('level_height', 4.0)

    def data(self, name, credit=None):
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
        if not c or (c.get('until') and c['until'] <= self.today):
            return None
        return {k: c[k] for k in ('from', 'until', 'note') if c.get(k)}

    def xy(self, lon, lat):
        return ((lon - self.lon0) * self.kx, (lat - self.lat0) * self.ky)

    def z_of(self, level):
        return _interp_tab(level, self.ztab, self.h, 0)

    def level_of(self, z):
        return _interp_tab(z, self.ztab, 1.0 / self.h, 1)

    def snap(self, level):
        r = round(level)
        d = level - r
        return float(r) if abs(d) <= SNAP_LEVEL else round(r + math.copysign((abs(d) - SNAP_LEVEL) * 0.5 / (0.5 - SNAP_LEVEL), d), 2)

    def note(self, section, text):
        self.notes[section].append(text)

    # -- 1. read OSM
    def read(self):
        self.nodes, self.ways, self.rels, self.node_xy, dead = {}, {}, {}, {}, 0
        self.edit_osm()
        self.survey_platforms()
        renames = self.cfg.get('level_map') or {}
        if renames:
            self.osm = dict(self.osm, elements=[dict(e) for e in self.osm['elements']])
            renamed = 0
            for e in self.osm['elements']:
                lv = (e.get('tags') or {}).get('level')
                if lv is not None and (new := rename_levels(e['tags'], renames)) != lv:
                    e['tags'] = dict(e['tags'], level=new)
                    renamed += 1
            if renamed:
                self.note('input', f'level=* of {renamed} things renamed (level_map)')
        shifts = [(box(*b[:4]), b[4]) for b in self.cfg.get('level_shift', [])]
        if shifts:
            shifted = 0
            for e in self.osm['elements']:
                if 'level' not in e.get('tags', {}):
                    continue
                pts = ([e] if e['type'] == 'node' else
                       [g for g in e.get('geometry') or [] if g] if e['type'] == 'way' else
                       [g for m in e.get('members', []) for g in m.get('geometry') or [] if g])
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
                e['xy'] = self.node_xy[e['id']] = self.xy(e['lon'], e['lat'])
                if is_dead(e['tags']):
                    dead += 1
                else:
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
                if t.get('highway') == 'construction' and t.get('construction') in WALK_HIGHWAYS and date and (
                        date > self.today or e['id'] < 0):
                    kind = t['construction']
                    e['tags'] = t = {k: v for k, v in t.items() if k not in ('construction', 'opening_date', 'start_date')}
                    t['highway'] = kind
                    if date > self.today:
                        e['opens'] = self.cfg.get('opens', {}).get('date', date)
                        self.note('opening later (in the model, closed until then)',
                                  f'way {e["id"]} ({kind} level={t.get("level")}): OSM start date {date}, closed until {e["opens"]}')
                    else:
                        self.note('reopened (station table)', f'way {e["id"]} ({kind}): open since {date}')
                e['dead'] = is_dead(e['tags'])
                dead += e['dead']
                self.ways[e['id']] = e
            elif is_dead(e['tags']):
                dead += 1
            else:
                self.rels[e['id']] = e
        self.note('input', f'{len(self.nodes)} tagged nodes, {len(self.ways)} ways, {len(self.rels)} relations; '
                           f'{dead} skipped as not open today (construction / proposed / razed / disused)')
        self.osm_date = (self.osm.get('osm3s') or {}).get('timestamp_osm_base', '')[:10]

    def edit_osm(self):
        edits = self.cfg.get('osm_edits')
        if not edits:
            return
        els = [dict(e) for e in self.osm['elements']]
        at, by_key, node_ways = {}, defaultdict(list), defaultdict(list)
        for idx, e in enumerate(els):
            by_key[(e['type'], e['id'])].append(idx)
            if e['type'] == 'node':
                at[e['id']] = {'lon': e['lon'], 'lat': e['lat']}
            elif e['type'] == 'way' and e.get('geometry') and e.get('nodes'):
                for n, g in zip(e['nodes'], e['geometry']):
                    if g:
                        at.setdefault(n, {'lon': g['lon'], 'lat': g['lat']})
                    node_ways[n].append(idx)
        ll = lambda x, y: {'lon': self.lon0 + x / self.kx, 'lat': self.lat0 + y / self.ky}
        named, fresh, count = {}, [-1], Counter()

        def new_node(x, y):
            nid = fresh[0]
            at[nid] = ll(x, y)
            fresh[0] -= 1
            return nid

        for op in edits:
            kind = op[0]
            if kind == 'node':
                named[op[1]] = new_node(op[2], op[3])
            elif kind == 'move':
                if op[1] not in at:
                    self.note('config', f'osm_edits move {op[1]}: no such node in the download, not used')
                    continue
                at[op[1]] = ll(op[2], op[3])
                for idx in by_key.get(('node', op[1]), ()):
                    if els[idx] is not None:
                        els[idx].update(at[op[1]])
                for idx in set(node_ways.get(op[1], ())):
                    w = els[idx]
                    if w is not None and w.get('geometry'):
                        w['geometry'] = [dict(at[n]) if n == op[1] else g for n, g in zip(w['nodes'], w['geometry'])]
            elif kind == 'tags':
                hit = [els[idx] for idx in by_key.get((op[1], op[2]), ()) if els[idx] is not None]
                if not hit:
                    self.note('config', f'osm_edits tags {op[1]} {op[2]}: no such element in the download, not used')
                    continue
                for e in hit:
                    e['tags'] = {k: v for k, v in {**(e.get('tags') or {}), **op[3]}.items() if v is not None}
            elif kind == 'drop':
                idxs = [idx for idx in by_key.get(('way', op[1]), ()) if els[idx] is not None]
                if not idxs:
                    self.note('config', f'osm_edits drop {op[1]}: no such way in the download, not used')
                    continue
                for idx in idxs:
                    els[idx] = None
            elif kind == 'way':
                ids, here = [], {}
                for r in op[1]:
                    if isinstance(r, (list, tuple)):
                        ids.append(here.setdefault((r[0], r[1]), new_node(r[0], r[1])))
                    else:
                        ids.append(named.get(r, r))
                if any(n not in at for n in ids):
                    self.note('config', f'osm_edits way {op[1]}: a node of it is not in the download, not used')
                    continue
                idx = len(els)
                els.append({'type': 'way', 'id': fresh[0], 'nodes': ids, 'geometry': [dict(at[n]) for n in ids],
                            'tags': dict(op[2]), 'holes': op[3] if len(op) > 3 else None})
                by_key[('way', fresh[0])].append(idx)
                for n in ids:
                    node_ways[n].append(idx)
                fresh[0] -= 1
            else:
                self.note('config', f'osm_edits {op}: not understood, not used')
                continue
            count[kind] += 1
        self.osm = dict(self.osm, elements=[e for e in els if e is not None])
        self.note('input', 'OpenStreetMap corrected from the station table (osm_edits): '
                  + ', '.join(f'{n} {k}' for k, n in sorted(count.items())))

    def survey_platforms(self):
        file = self.data('platform_outlines.geojson')
        if not file:
            return
        mapped = {key_of(r) for e in self.osm['elements'] for t in [e.get('tags') or {}]
                  if t.get('railway') == 'platform' or (t.get('public_transport') == 'platform' and t.get('train') == 'yes')
                  for r in re.split(r'[;/,]', t.get('ref') or '') if r.strip()}
        els, used = list(self.osm['elements']), []
        nid = min([0] + [e['id'] for e in els]) - 1000000
        for f in file['features']:
            ref = f['properties'].get('ref')
            if not ref or {key_of(r) for r in ref.split(';')} & mapped:
                continue
            ring = f['geometry']['coordinates'][0]
            ids = list(range(nid, nid - (len(ring) - 1), -1))
            nid -= len(ring) - 1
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
        rings, ids = {'outer': [], 'inner': []}, set()
        key = lambda p: (round(p[0], 3), round(p[1], 3))
        for role in rings:
            segs = []
            for m in rel['members']:
                if m['type'] != 'way' or not m.get('geometry') or (m.get('role') or 'outer') != role:
                    continue
                pts = [self.xy(g['lon'], g['lat']) for g in m['geometry'] if g]
                if len(pts) >= 2:
                    segs.append(pts)
                if m['ref'] in self.ways:
                    ids.update(self.ways[m['ref']]['nodes'])
            while segs:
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

    # -- 2. areas, paths and lifts
    def collect(self):
        self.areas, self.rooms, self.walk, self.lifts, self.buildings, lift_polys = [], [], {}, [], [], []
        near = prep(self.extent.buffer(40))

        def area_kind(t, is_rel):
            hw = t.get('highway')
            if hw == 'elevator':
                return 'lift'
            if t.get('railway') == 'platform' or t.get('public_transport') == 'platform' or hw == 'platform':
                return 'platform'
            if 'building' in t or 'building:part' in t:
                return 'building'
            if hw in ('pedestrian', 'footway', 'path', 'corridor') and (is_rel or t.get('area') == 'yes'):
                return 'floor' if (t.get('indoor') not in (None, 'no') or t.get('tunnel') not in (None, 'no')) else 'plaza'
            if t.get('indoor') in ('corridor', 'area') and hw is None:
                return 'floor'
            if 'level' in t and (t.get('indoor') == 'room' or t.get('room') or any(
                    k in t for k in ('shop', 'amenity', 'office', 'craft', 'tourism', 'disused:shop', 'disused:amenity'))):
                return 'deck' if t.get('amenity') in ('parking', 'motorcycle_parking', 'bus_station', 'bicycle_parking', 'taxi') else 'room'
            return 'deck' if t.get('man_made') == 'bridge' else None

        def add_area(kind, polys, ids, t, src):
            lv = parse_levels(t)
            if kind == 'building':
                if t.get('location') != 'underground':
                    self.buildings += [(p, t, src) for p in polys]
                return
            if kind == 'deck':
                self.buildings += [(p, dict(t, _deck='yes'), src) for p in polys]
                return
            if kind == 'lift':
                if not no_entry(t):
                    lift_polys += [{'poly': p, 'ids': set(ids), 'levels': set(lv or []), 'src': src} for p in polys]
                return
            if kind == 'room':
                self.rooms += [{'poly': p, 'level': lv[0], 'tags': t, 'src': src} for p in polys]
                return
            if no_entry(t):
                return
            if lv and len(lv) > 1:
                self.note('skipped', f'{src}: walkable area on several levels ({t.get("level")}), a slope; only the paths drawn on it are used')
                return
            refs = sorted({r.strip() for k in ('ref', 'local_ref', 'loc_ref')
                           for r in re.split(r'[;,/]', t.get(k, '')) if r.strip()}, key=lambda r: (len(r), r))
            covered = t.get('covered') not in (None, 'no') or t.get('shelter') == 'yes'
            indoor = t.get('indoor') not in (None, 'no') or bool(lv and lv[0] < 0)
            for p in polys:
                self.areas.append({'kind': kind, 'level': lv[0] if lv else None, 'poly': p, 'ids': set(ids), 'tags': t,
                                   'refs': refs, 'src': [src], 'name': '' if kind == 'platform' else t.get('name', ''),
                                   'uic': t.get('uic_ref'), 'indoor': indoor, 'covered': covered, 'float': self.floats(t)})

        for w in self.ways.values():
            t = w['tags']
            if w['dead'] or not t:
                continue
            src, kind, hw = f'way {w["id"]}', area_kind(t, False), t.get('highway')
            if kind == 'platform' and not (w['closed'] and t.get('area') != 'no'):
                add_area('platform', clean_polys(LineString(w['pts']).buffer(num(t.get('width'), 2.4) / 2, cap_style=2, join_style=2)),
                         w['nodes'], t, src)
            elif kind and w['closed']:
                add_area(kind, clean_polys(Polygon(w['pts'], w.get('holes'))), w['nodes'], t, src)
            elif hw in WALK_HIGHWAYS and not no_entry(t) and near.intersects(LineString(w['pts'])):
                if not (hw in ROAD_HIGHWAYS and (t.get('sidewalk') == 'separate' or t.get('sidewalk:both') == 'separate' or t.get('tunnel') == 'yes')):
                    self.walk[w['id']] = w
        for r in self.rels.values():
            if (kind := area_kind(r['tags'], True)):
                polys, ids = self.rel_polygons(r)
                add_area(kind, polys, ids, r['tags'], f'relation {r["id"]}')

        used = [False] * len(lift_polys)
        for i, a in enumerate(lift_polys):
            if used[i]:
                continue
            pile, used[i], grown = [a], True, True
            while grown:
                grown = False
                for j, b in enumerate(lift_polys):
                    if not used[j] and any(b['poly'].distance(c['poly']) < 0.3 for c in pile):
                        pile.append(b)
                        used[j] = grown = True
            u = unary_union([c['poly'] for c in pile])
            self.lifts.append({'ids': set().union(*[c['ids'] for c in pile]), 'xy': (u.centroid.x, u.centroid.y), 'poly': u,
                               'levels': set().union(*[c['levels'] for c in pile]),
                               'src': ', '.join(c['src'] for c in pile), 'wheelchair': True})
        for n in self.nodes.values():
            t = n['tags']
            if t.get('highway') == 'elevator' and not no_entry(t):
                pile = next((l for l in self.lifts if l['poly'] is not None and l['poly'].distance(Point(n['xy'])) < 1.0), None)
                if pile:
                    pile['ids'].add(n['id'])
                    pile['levels'] |= set(parse_levels(t) or [])
                    pile['src'] += f', node {n["id"]}'
                else:
                    self.lifts.append({'ids': {n['id']}, 'xy': n['xy'], 'poly': None, 'levels': set(parse_levels(t) or []),
                                       'src': f'node {n["id"]}', 'wheelchair': t.get('wheelchair') != 'no'})
        self.lift_of = {n: i for i, l in enumerate(self.lifts) for n in l['ids']}

        for x, y in self.cfg.get('squares', []):
            found = [(p, w) for w in self.ways.values() if w['closed'] and not w['dead'] and w['tags'].get('place') == 'square'
                     if (p := Polygon(w['pts'])).is_valid and p.covers(Point(x, y))]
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
        self.areas.sort(key=lambda a: bool(a.get('square')))
        for a in self.areas:
            a['osm_level'] = a['level']
        for l in self.lifts:
            l['osm_levels'] = set(l['levels'])
        self.pinned = {}
        for x, y, lvl in self.cfg.get('structures', []):
            near = [(LineString(w['pts']).distance(Point(x, y)), wid) for wid, w in self.walk.items()
                    if self.floats(w['tags']) and not parse_levels(w['tags']) and w['tags'].get('highway') != 'steps']
            if near and min(near)[0] <= 15:
                self.pinned[min(near)[1]] = float(lvl)
            else:
                self.note('config', f'structures [{x}, {y}, {lvl}]: no path on a bridge or in a tunnel without level=* within 15 m')

    @staticmethod
    def floats(t):
        return t.get('bridge') not in (None, 'no') or t.get('tunnel') not in (None, 'no') or t.get('layer') not in (None, '0')

    def extend_platforms(self):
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
                    if g0.distance(g1) <= 20:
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
        groups, rest = defaultdict(list), []
        for a in self.areas:
            (groups[(tuple(a['refs']), a['level'], a['uic'])] if a['kind'] == 'platform' and a['refs'] else rest).append(a)
        for items in groups.values():
            if len(items) == 1:
                rest.append(items[0])
                continue
            u = unary_union([a['poly'].buffer(0.35, join_style=2) for a in items]).buffer(-0.35, join_style=2)
            for p in clean_polys(u):
                parts = [a for a in items if a['poly'].representative_point().distance(p) < 0.5]
                if parts:
                    rest.append({**parts[0], 'poly': p, 'ids': set().union(*[a['ids'] for a in parts]),
                                 'src': [s for a in parts for s in a['src']],
                                 'covered': any(a['covered'] for a in parts), 'indoor': any(a['indoor'] for a in parts)})
        self.areas = rest

    # -- 3. levels
    def rail_levels(self, final):
        rails = {wid: w for wid, w in self.ways.items() if not w['dead'] and w['tags'].get('railway') in RAILWAYS}
        level, plats = {}, []
        for a in self.areas:
            if a['kind'] != 'platform' or (final and a['level'] is None):
                continue
            modes = {s['mode'] for s in self.stops if s.get('area') is a}
            kinds = (({'rail', 'narrow_gauge', 'light_rail'} if 'train' in modes else set())
                     | ({'tram', 'light_rail'} if 'tram' in modes else set()))
            if kinds:
                plats.append((a, kinds, a['poly'].buffer(6)))
        self.rail_along = defaultdict(list)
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
                    if other not in done and other not in level and rails[other]['tags']['railway'] == w['tags']['railway']:
                        heapq.heappush(heap, (d + line_len(rails[other]['pts']), other, lvl))
        for wid, w in rails.items():
            if wid not in level:
                t = w['tags']
                on = t.get('tunnel') == 'yes' or t.get('bridge') == 'yes'
                level[wid] = num(t.get('layer'), -1.0 if t.get('tunnel') == 'yes' else 1.0) if final and on else 0.0
        return level

    def crossing_bounds(self):
        rail = self.rail_levels(final=False)
        lines = [(wid, LineString(self.ways[wid]['pts'])) for wid in rail]
        if not lines:
            return {}
        tree, out = STRtree([l for _, l in lines]), {}

        def layer_of(t):
            if t.get('layer') is not None:
                return num(t['layer'], 0.0)
            return 1.0 if t.get('bridge') not in (None, 'no') else (-1.0 if t.get('tunnel') not in (None, 'no', 'building_passage') else 0.0)

        for wid, w in self.walk.items():
            t = w['tags']
            if parse_levels(t) or t.get('highway') == 'steps' or not self.floats(t) or len(w['pts']) < 2:
                continue
            mine, wnodes, over, under = layer_of(t), set(w['nodes']), [], []
            for k in tree.query(LineString(w['pts']), predicate='intersects'):
                rid = lines[int(k)][0]
                r = self.ways[rid]
                if wnodes & set(r['nodes']):
                    continue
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
        table, moved = [l for l, _ in self.ztab], False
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
            if lvl is not None:
                self.pinned[wid] = lvl
                moved = True
                t = w['tags']
                self.note('levels inferred from the tracks a path crosses',
                          f'way {wid} at ({w["pts"][0][0]:.0f}, {w["pts"][0][1]:.0f}), {line_len(w["pts"]):.0f} m, '
                          f'layer={t.get("layer")} bridge={t.get("bridge")} tunnel={t.get("tunnel")}, no level: {words}, '
                          f'but its ends put it at {z:+.1f} m -> level {lvl:g}')
        return moved

    def solve_levels(self):
        claims, lift_levels = defaultdict(Counter), defaultdict(set)
        for a in self.areas:
            a['level'] = a['osm_level']
        for l in self.lifts:
            l['levels'] = set(l['osm_levels'])
        for section in ('fixed', 'guess', 'platforms on the level of their track', 'lifts without a level in OSM'):
            self.notes.pop(section, None)
        rail = self.rail_levels(final=False)
        for a in self.areas:
            if a['kind'] == 'platform' and a['level'] is None and not a['float'] and any(
                    s['mode'] == 'train' for s in self.stops if s.get('area') is a):
                here = [(along, rail[wid]) for wid, items in self.rail_along.items() for along, b in items if b is a]
                a['level'] = max(here)[1] if here else 0.0
                if a['level'] != 0:
                    self.note('platforms on the level of their track',
                              f'platform {",".join(a["refs"])} ({a["src"][0]}): no level in OSM, its track is on level {a["level"]:g}')
        dsu = _DSU()
        find, union = dsu.find, dsu.union
        walk_nodes = defaultdict(list)
        for wid, w in self.walk.items():
            for i, n in enumerate(w['nodes']):
                walk_nodes[n].append((wid, i))
        self.walk_nodes = walk_nodes

        tree = STRtree([a['poly'] for a in self.areas]) if self.areas else None
        rings = Counter(n for a in self.areas for n in a['ids'])
        for a in self.areas:
            a['inner'] = set()
        if tree is not None:
            for wid, w in self.walk.items():
                t = w['tags']
                if parse_levels(t) or self.floats(t):
                    continue
                steps = t.get('highway') == 'steps'
                for i, (n, p) in enumerate(zip(w['nodes'], w['pts'])):
                    if n in self.lift_of or (steps and 0 < i < len(w['nodes']) - 1):
                        continue
                    for k in tree.query(Point(p), predicate='intersects'):
                        a = self.areas[int(k)]
                        if steps and n not in a['ids'] and (rings[n] or any(
                                o != wid and self.floats(self.walk[o]['tags']) for o, _ in walk_nodes[n])):
                            continue
                        if n in a['ids'] or (not a['float'] and not a['indoor'] and a['level'] in (None, 0)):
                            a['inner'].add(n)
        off, off_levelled = defaultdict(set), defaultdict(set)
        for wid, w in self.walk.items():
            if w['tags'].get('highway') != 'steps':
                continue
            ends = (w['nodes'][0], w['nodes'][-1])
            for target, cond in ((off, lambda n: any(o != wid for o, _ in walk_nodes[n])),
                                 (off_levelled, lambda n: not parse_levels(w['tags']) and (rings[n] > 1 or any(o != wid for o, _ in walk_nodes[n])))):
                onward = [n for n in ends if cond(n)]
                if len(onward) == 1:
                    target[onward[0]].add(ends[0] if onward[0] == ends[1] else ends[1])
        for a in self.areas:
            members = [n for n in (a['ids'] | a['inner']) if n not in self.lift_of]
            have, excl = set(members), (off if a['osm_level'] is None else off_levelled)
            a['members'] = members = [n for n in members if not (excl.get(n, set()) & have)]
            if a['level'] is not None:
                for n in members:
                    claims[n][a['level']] += 1
            else:
                for n in members[1:]:
                    union(members[0], n)

        for wid, w in self.walk.items():
            lv = [self.pinned[wid]] if wid in self.pinned else parse_levels(w['tags'])
            w['lv'], w['inferred'] = lv, wid in self.pinned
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
                if dist(self.walk[wid]['pts'][i], (x, y)) <= (20 if kind == 'bridge' else 40) \
                        and self.walk[wid]['nodes'][i] not in self.lift_of:
                    claims[self.walk[wid]['nodes'][i]][round(self.level_of(z), 3)] += 1
                    continue
            self.note('layers', f'spot height {name} ({z:+.1f} m at {x:.0f}, {y:.0f}): no {kind} path near it, not used')
        for x, y, lvl in self.cfg.get('ground', []):
            if spots:
                wid, i = min(spots, key=lambda s: dist(self.walk[s[0]]['pts'][s[1]], (x, y)))
                if dist(self.walk[wid]['pts'][i], (x, y)) <= 40 and self.walk[wid]['nodes'][i] not in self.lift_of:
                    claims[self.walk[wid]['nodes'][i]][float(lvl)] += 1

        group_level = {}
        tall = [(w['nodes'][0], w['nodes'][-1]) for w in self.walk.values()
                if w['free'] and not w['lv'] and w['tags'].get('highway') == 'steps'
                and (num(w['tags'].get('step_count')) or 0) * STEP_RISE > 2.0]

        def regroup():
            votes = defaultdict(Counter)
            for n, c in claims.items():
                if n in dsu.p or find(n) != n:
                    votes[find(n)].update(c)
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
            if n in self.lift_of:
                return None
            g = find(n)
            if g in group_level:
                return group_level[g]
            c = claims.get(n)
            return next(iter(c)) if c and len(c) == 1 else None

        self.wl = {}
        todo = [wid for wid, w in self.walk.items() if w['lv'] and len(w['lv']) > 1]
        regroup()
        progress = True
        while todo and progress:
            progress = False
            for wid in list(todo):
                w = self.walk[wid]
                lo, hi = w['lv'][0], w['lv'][-1]
                a, b, inc = known(w['nodes'][0]), known(w['nodes'][-1]), self.incline_sign(w['tags'])
                vote = sum(sign if abs(val - lo) < 0.01 else (-sign if abs(val - hi) < 0.01 else 0)
                           for val, sign in ((a, 1), (b, -1)) if val is not None)
                if vote == 0 and not inc:
                    continue
                up = vote > 0 if vote else inc > 0
                if vote and inc and (vote > 0) != (inc > 0):
                    self.note('fixed', f'way {wid} ({w["tags"].get("highway")} level={w["tags"]["level"]}): '
                                       f'incline={w["tags"].get("incline")} contradicts the levels it connects; connections win')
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
                               'nothing levelled at its ends, assumed to rise in drawing direction')
            self.wl[wid] = self.spread(w, w['lv'][0], w['lv'][-1], known)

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

        var, fixed, eqs = {}, {}, []
        key_of_node = lambda n, wid: ('lift', n, wid) if n in self.lift_of else (('ground', n) if n in split else find(n))

        def register(k, n):
            if k not in var and k not in fixed:
                lvl = known(n) if not isinstance(k, tuple) else None
                if lvl is not None:
                    fixed[k] = self.z_of(lvl)
                else:
                    var[k] = len(var)

        for wid, w in self.walk.items():
            if not w['free']:
                continue
            t, pts, ns = w['tags'], w['pts'], w['nodes']
            steps, inc, total = t.get('highway') == 'steps', self.incline_sign(t), line_len(pts) or 0.1
            rise = (inc * ((c * STEP_RISE) if (c := num(t.get('step_count'))) else min(total * STAIR_SLOPE, 12.0))
                    if steps and inc else None)
            for i in range(len(ns) - 1):
                ku, kv = key_of_node(ns[i], wid), key_of_node(ns[i + 1], wid)
                register(ku, ns[i])
                register(kv, ns[i + 1])
                if w['soft']:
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
                else:
                    eqs.append((ku, kv, (0.05 if steps else 1.0) / seg, 0.0))
        ground = [(wid, w) for wid, w in self.walk.items() if not w['lv'] and not self.floats(w['tags'])
                  and w['tags'].get('highway') != 'steps']
        gtree = STRtree([LineString(w['pts']) for _, w in ground]) if ground else None
        for a in self.areas:
            if a['level'] is not None or not a['members'] or any(n in walk_nodes for n in a['members']) or gtree is None:
                continue
            wid, w = ground[int(gtree.nearest(a['poly']))]
            if LineString(w['pts']).distance(a['poly']) <= ISLAND_LINK:
                c = a['poly'].centroid
                i = min(range(len(w['pts'])), key=lambda i: dist(w['pts'][i], (c.x, c.y)))
                k, kv = find(a['members'][0]), key_of_node(w['nodes'][i], wid)
                register(k, a['members'][0])
                register(kv, w['nodes'][i])
                if k != kv:
                    eqs.append((k, kv, 50.0, 0.0))

        zs = self.least_squares(var, fixed, eqs)
        table_levels, refit = [l for l, _ in self.ztab], False
        for s in ([] if measured else self.stops):
            if s.get('anchor') is not None and s['anchor'] in walk_nodes:
                k = find(s['anchor'])
                if k in var and k not in fixed:
                    fixed[k] = self.z_of(min(table_levels, key=lambda l: abs(self.z_of(l) - zs.get(k, 0.0))))
                    refit = True
        for a in self.areas:
            if a['level'] is None and a['members']:
                k = find(a['members'][0])
                a['level'] = min(table_levels, key=lambda l: abs(self.z_of(l) - fixed.get(k, zs.get(k, 0.0))))
                if k in var:
                    fixed[k] = self.z_of(a['level'])
                    refit = True
            elif a['level'] is None:
                a['level'] = 0.0
        if refit:
            zs = self.least_squares({k: i for i, k in enumerate(k for k in var if k not in fixed)}, fixed, eqs)
        for l in self.lifts:
            if not l['osm_levels']:
                on = sorted({a['level'] for a in self.areas if a['ids'] & l['ids'] and float(a['level']).is_integer()} - l['levels'])
                if on:
                    l['levels'] |= set(on)
                    self.note('lifts without a level in OSM',
                              f'{l["src"]} at ({l["xy"][0]:.0f}, {l["xy"][1]:.0f}): stands on the outline of '
                              + ' and '.join(f'{a["kind"]} {",".join(a["refs"]) or a["name"] or a["src"][0]} (level {a["level"]:g})'
                                             for a in self.areas if a['ids'] & l['ids'] and a['level'] in on) + ': serves those levels')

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

        for n, uses in walk_nodes.items():
            if n in self.lift_of or n in split or len(uses) < 2:
                continue
            lv = defaultdict(list)
            for wid, i in uses:
                lv[self.wl[wid][i]].append((wid, i))
            if len(lv) < 2:
                continue
            own = parse_levels(self.nodes.get(n, {}).get('tags', {}))
            main = own[0] if (own and len(own) == 1 and own[0] in lv) else max(lv, key=lambda l: (len(lv[l]), -abs(l)))
            for lvl, items in lv.items():
                if lvl == main:
                    continue
                for wid, i in items:
                    w, p = self.walk[wid], self.node_xy[n]
                    far = w['nodes'][0] if i else w['nodes'][-1]
                    if not w['free'] and far in self.lift_of and line_len(w['pts']) <= 12:
                        self.wl[wid] = [main] * len(w['nodes'])
                        self.lifts[self.lift_of[far]]['levels'].add(main)
                        self.note('fixed', f'way {wid} at ({p[0]:.0f}, {p[1]:.0f}): tagged level {lvl:g}, but it joins '
                                           f'the lift {self.lifts[self.lift_of[far]]["src"]} to a path on level {main:g}; taken as level {main:g}')
                    else:
                        self.wl[wid][i] = main
                        self.note('fixed', f'node {n} at ({p[0]:.0f}, {p[1]:.0f}): way {wid} (level {lvl:g}) meets level '
                                           f'{main:g} without stairs or lift; its last piece is treated as a slope')

        for wid, w in self.walk.items():
            lv = self.wl[wid]
            if not w['free'] or w['tags'].get('highway') != 'steps' or len(lv) < 3:
                continue
            lo, hi = min(lv[0], lv[-1]), max(lv[0], lv[-1])
            loose = [i for i in range(1, len(lv) - 1) if len(walk_nodes[w['nodes'][i]]) == 1 and w['nodes'][i] not in self.lift_of]
            if len(loose) == len(lv) - 2 and any(not (lo - 0.01 <= lv[i] <= hi + 0.01) for i in loose):
                total, run = line_len(w['pts']) or 1.0, 0.0
                for i in range(1, len(lv) - 1):
                    run += dist(w['pts'][i - 1], w['pts'][i])
                    lv[i] = round(lv[0] + (lv[-1] - lv[0]) * run / total, 2)
                self.note('fixed', f'way {wid} (steps) at ({w["pts"][0][0]:.0f}, {w["pts"][0][1]:.0f}): incline={w["tags"].get("incline")}'
                                   f' step_count={w["tags"].get("step_count")} contradicts the levels of its ends '
                                   f'({lv[0]:g} and {lv[-1]:g}); the ends win, the nodes between them are put on the line from one to the other')

    def spot_heights(self):
        want = dict(self.cfg.get('spot_heights', []))
        out = [(x, y, z, kind, 'from the station table') for x, y, z, kind in self.cfg.get('spots', [])]
        file = self.data('heights.json', ['© swisstopo', 'Geodaten Stadt Bern']) if want else None
        for h in (file or {}).get('heights', []):
            if h['id'] in want and h.get('rel_m') is not None:
                out.append((*self.xy(h['lon'], h['lat']), h['rel_m'], want[h['id']], h['id']))
        return out

    @staticmethod
    def incline_sign(t):
        v = t.get('incline')
        if not v:
            return 0
        if v in ('up', 'down'):
            return 1 if v == 'up' else -1
        n = num(v)
        return 0 if not n else (1 if n > 0 else -1)

    def spread(self, w, first, last, known):
        pts, ns, lo, hi = w['pts'], w['nodes'], min(first, last), max(first, last)
        pins = {0: first, len(ns) - 1: last}
        for i in range(1, len(ns) - 1):
            if (k := known(ns[i])) is not None and lo - 0.01 <= k <= hi + 0.01:
                pins[i] = k
        idx, out = sorted(pins), [None] * len(ns)
        for a, b in zip(idx, idx[1:]):
            total, run = line_len(pts[a:b + 1]) or 1.0, 0.0
            for i in range(a, b + 1):
                if i > a:
                    run += dist(pts[i - 1], pts[i])
                out[i] = round(pins[a] + (pins[b] - pins[a]) * run / total, 2)
        return out

    def least_squares(self, var, fixed, eqs):
        n = len(var)
        if not n:
            return {}
        diag, rhs, iu, iv, ww = np.full(n, 1e-7), np.zeros(n), [], [], []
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
        mul = lambda x: diag * x - (np.bincount(iu, ww * x[iv], n) + np.bincount(iv, ww * x[iu], n) if len(iu) else 0)
        x = np.zeros(n)
        r = rhs - mul(x)
        zv = r / diag
        p, rz, target = zv.copy(), float(r @ zv), 1e-10 * max(float(rhs @ rhs), 1e-12)
        for _ in range(40000):
            if float(r @ r) <= target:
                break
            ap = mul(p)
            alpha = rz / float(p @ ap)
            x += alpha * p
            r -= alpha * ap
            zv = r / diag
            rz2 = float(r @ zv)
            p, rz = zv + (rz2 / rz) * p, rz2
        return {k: float(x[i]) for k, i in var.items()}

    # -- 4. graph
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
            self.gmeta[i]['off'] = True
        return i

    def edge(self, a, b, kind, length=None, **attrs):
        if a == b:
            return None
        e = {'a': a, 'b': b, 'kind': kind, 'len': dist(self.gn[a], self.gn[b]) if length is None else length,
             **{k: v for k, v in attrs.items() if v not in (None, False, '')}}
        self.edges.append(e)
        return e

    def build_graph(self):
        self.gn, self.gmeta, self.gkey, self.edges, self.connectors = [], [], {}, [], []
        btree = STRtree([b[0] for b in self.buildings]) if self.buildings else None

        def under_roof(p):
            best = None
            for k in (btree.query(Point(p), predicate='intersects') if btree is not None else ()):
                t = self.buildings[int(k)][1]
                if not t.get('_deck'):
                    best = (best or 'covered') if (t.get('building') == 'roof' or t.get('building:part') == 'roof') else 'indoor'
            return best

        for wid, w in self.walk.items():
            t, lv, hw, pts, ns = w['tags'], self.wl[wid], w['tags'].get('highway'), w['pts'], w['nodes']
            inside = [self.extent.covers(Point(p)) for p in pts]
            if not any(inside):
                continue
            conveying = t.get('conveying') if t.get('conveying') not in (None, 'no') else None
            base = ('escalator' if conveying else 'stairs') if hw == 'steps' else None
            explicit = t.get('indoor') not in (None, 'no') or t.get('tunnel') == 'yes'
            covered = t.get('covered') not in (None, 'no') or t.get('tunnel') == 'building_passage'
            mapped, where = (None if w.get('inferred') else w['lv']), None
            if not explicit and not covered:
                mid = LineString(pts).interpolate(0.5, normalized=True)
                where = under_roof((mid.x, mid.y)) if not (mapped and max(mapped) < 0) else 'indoor'
                if where == 'indoor' and not mapped:
                    where = 'covered'
            outdoor = not explicit and where != 'indoor'
            covered = outdoor and (covered or where == 'covered')
            opens = None
            if w.get('opens', '') > self.today:
                opens = self.opening = getattr(self, 'opening', None) or {
                    k: v for k, v in (('until', w['opens']), ('note', self.cfg.get('opens', {}).get('note'))) if v}
            attrs = {'outdoor': outdoor, 'covered': covered, 'name': t.get('name'), 'closed': opens,
                     'wheelchair': False if t.get('wheelchair') == 'no' else None}
            ids = [self.node((n, lv[i]), pts[i][0], pts[i][1], lv[i], osm=n,
                             float=self.floats(t) and not mapped) if inside[i] else None for i, n in enumerate(ns)]
            sloped = False
            for i in range(len(ns) - 1):
                a, b = ids[i], ids[i + 1]
                if a is None or b is None:
                    continue
                built = not outdoor or (w['lv'] and len(w['lv']) > 1) or (float(lv[i]).is_integer() and float(lv[i + 1]).is_integer())
                kind = base or ('ramp' if built and abs(lv[i] - lv[i + 1]) >= 0.005 else 'walk')
                extra = dict(attrs)
                if kind == 'escalator' and conveying in ('forward', 'backward'):
                    if conveying == 'backward':
                        a, b = b, a
                    extra['oneway'] = True
                self.edge(a, b, kind, dist(pts[i], pts[i + 1]), way=wid, **extra)
                sloped = sloped or kind == 'ramp'
            if (base or sloped or (w['lv'] and len(w['lv']) > 1)) and all(inside):
                keep = simplify_idx([(p[0], p[1], self.z_of(l)) for p, l in zip(pts, lv)], 0.15)
                c = {'kind': base or 'ramp', 'line': [[round(pts[i][0], 2), round(pts[i][1], 2), lv[i]] for i in keep],
                     'closed': opens, 'width': num(t.get('width')) or {'stairs': 2.0, 'escalator': 1.0}.get(base, 3.0), 'way': wid}
                if base == 'escalator' and conveying in ('forward', 'backward'):
                    c['oneway'] = 'up' if (lv[-1] > lv[0]) == (conveying == 'forward') else 'down'
                self.connectors.append(c)
                if base and abs(lv[0] - lv[-1]) < 0.005:
                    self.note('same-level stairs', f'way {wid} at ({pts[0][0]:.0f}, {pts[0][1]:.0f}) level {lv[0]:g}'
                              + ('' if w['lv'] else ' (no level in OSM, no height difference found)'))
                if (rise := abs(self.z_of(lv[0]) - self.z_of(lv[-1]))) > 9 and base:
                    self.note('big jumps', f'way {wid} ({base}) at ({pts[0][0]:.0f}, {pts[0][1]:.0f}) from level {lv[0]:g} to '
                                           f'{lv[-1]:g}: {rise:.0f} m in one flight, drawn {line_len(pts):.0f} m long')
        self.add_lifts()

    def add_links(self):
        for x1, y1, x2, y2, lvl in self.cfg.get('links', []):
            ends = []
            for p in ((x1, y1), (x2, y2)):
                pt, best = Point(p), None
                for k, e in enumerate(self.edges):
                    a, b = self.gn[e['a']], self.gn[e['b']]
                    if e['kind'] == 'walk' and a[2] == lvl and b[2] == lvl:
                        seg = LineString([a[:2], b[:2]])
                        if (d := seg.distance(pt)) <= 8 and (best is None or d < best[0]):
                            q = seg.interpolate(seg.project(pt))
                            best = (d, k, (q.x, q.y))
                if best:
                    ends.append(self.split(best[1], best[2]))
            if len(ends) == 2 and ends[0] != ends[1]:
                self.edge(ends[0], ends[1], 'walk', outdoor=True, inferred=True)
                self.note('inferred links', f'link of the station table from ({self.gn[ends[0]][0]:.0f}, {self.gn[ends[0]][1]:.0f}) '
                          f'to ({self.gn[ends[1]][0]:.0f}, {self.gn[ends[1]][1]:.0f}) on level {lvl:g}, {dist(self.gn[ends[0]], self.gn[ends[1]]):.1f} m')
            else:
                self.note('config', f'links [{x1}, {y1}, {x2}, {y2}, {lvl}]: no path on level {lvl:g} within 8 m of one of its ends, left out')

    def add_lifts(self):
        for li, lift in enumerate(self.lifts):
            x, y = lift['xy']
            if not self.extent.covers(Point(x, y)):
                continue
            arrive = defaultdict(list)
            for k, i in list(self.gkey.items()):
                if len(k) == 2 and k[0] in lift['ids']:
                    arrive[k[1]].append(i)
            if lift['poly'] is not None:
                zone = prep(lift['poly'].buffer(0.25))
                for i, (gx, gy, lvl) in enumerate(self.gn):
                    if self.gmeta[i].get('osm') not in lift['ids'] and zone.covers(Point(gx, gy)):
                        arrive[lvl].append(i)
            lift['hubs'] = {}
            for lvl in sorted({l for l in lift['levels'] if float(l).is_integer()} | set(arrive)):
                if lift['poly'] is None and arrive.get(lvl):
                    hub = arrive[lvl][0]
                    self.gmeta[hub]['lift'] = li
                    for i in arrive[lvl][1:]:
                        self.edge(hub, i, 'walk', 0.0)
                else:
                    hub = self.node(('lift', li, lvl), x, y, lvl, lift=li, bare=not arrive.get(lvl))
                    for i in arrive.get(lvl, []):
                        self.edge(hub, i, 'walk', dist((x, y), self.gn[i]))
                lift['hubs'][lvl] = hub

    def finish_lifts(self):
        deg = Counter(n for e in self.edges for n in (e['a'], e['b']))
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
                    self.note('inferred links', f'lift {lift["src"]} at ({x:.0f}, {y:.0f}): OSM gives it level {lvl:g} '
                                                f'but draws no path to it there; linked to the nearest path on that level, {d:.1f} m away')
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

    # -- 5. stops
    def match_stops(self):
        train_platform = lambda a: a['tags'].get('train') == 'yes' and not any(a['tags'].get(k) == 'yes' for k in ('bus', 'tram', 'trolleybus'))
        self.stops = []
        plats = [a for a in self.areas if a['kind'] == 'platform']
        plat_keys = [{key_of(r) for r in a['refs']} for a in plats]
        shut = [c for c in self.cfg.get('closed', []) if self.shut(c) or c.get('remark')]
        ground = [(wid, i) for wid, w in self.walk.items() if not parse_levels(w['tags']) and not self.floats(w['tags'])
                  and w['tags'].get('highway') != 'steps' for i in range(len(w['nodes']))]
        stations = {n['tags'].get('uic_ref') for n in self.nodes.values() if n['tags'].get('railway') in ('station', 'halt')}
        for uic in self.cfg['uics']:
            st = self.platforms['stops'].get(uic)
            if not st:
                self.note('stops', f'{uic}: not in platforms.js')
                continue
            name, mode, edges = st
            if uic in self.cfg.get('modes', {}):
                mode = {'train': 't', 'tram': 'm', 'bus': 'b'}[self.cfg['modes'][uic]]
            for su, sx, sy, why in self.cfg.get('skip_edges', []):
                if su == uic and edges:
                    d, i = min((math.dist(self.xy(e[0] / 1e5, e[1] / 1e5), (sx, sy)), i) for i, e in enumerate(edges))
                    if d <= 10:
                        self.note('config', f'skip_edges: {name} [{uic}] edge {edges[i][2] or "(no letter)"} at ({sx}, {sy}) left out: {why}')
                        edges = edges[:i] + edges[i + 1:]
            road = {}
            if mode != 't' and (uic in stations or self.cfg.get('modes_from_osm')):
                road_tags = ([(Point(n['xy']), n['tags']) for n in self.nodes.values()
                              if n['tags'].get('public_transport') in ('stop_position', 'platform')]
                             + [(a['poly'], a['tags']) for a in plats if not train_platform(a)])
                for i, e in enumerate(edges):
                    ref = e[2] if len(e) > 2 and e[2] else ''
                    p = Point(self.xy(e[0] / 1e5, e[1] / 1e5))
                    on = [t for g, t in road_tags if ref and g.distance(p) <= STOP_SEARCH * 2
                          and key_of(ref) in {key_of(t.get(k, '')) for k in ('ref', 'local_ref')}
                          and any(t.get(k) == 'yes' for k in ('bus', 'trolleybus', 'tram'))]
                    if on:
                        road[i] = 'm' if any(t.get('tram') == 'yes' for t in on) else 'b'
                if any(m != mode for m in road.values()) or (road and uic in stations):
                    self.note('stops', f'{name} [{uic}]: edges {", ".join(edges[i][2] for i in road)} are bus or tram stops in OSM: mode from OSM')
            if mode != 't' and uic in stations:
                self.note('stops', f'{name} [{uic}]: ATLAS calls it "{MODES.get(mode, mode)}", OSM has a railway station with this number: taken as a train stop')
                mode = 't'
            for i, e in enumerate(edges):
                p, ref = self.xy(e[0] / 1e5, e[1] / 1e5), (e[2] if len(e) > 2 and e[2] else '')
                pt, kref, emode, atlas_level = Point(p), (key_of(ref) if ref else ''), road.get(i, mode), (e[4] if len(e) > 4 else None)
                if atlas_level not in (None, 0) and emode != 't' and not any(
                        a['level'] is not None and abs(a['level'] - atlas_level) <= 0.5 and a['poly'].distance(pt) <= 40
                        and (a['uic'] == uic or (a['tags'].get('name') and name.endswith(a['tags']['name']))
                             or any(a['tags'].get(k) == 'yes' for k in ('bus', 'tram', 'trolleybus'))) for a in plats):
                    self.note('stops', f'{name} {ref} [{uic}]: platforms.js says level {atlas_level:g}, OSM has no platform on that level within 40 m: taken as on the street')
                    atlas_level = None
                s = {'uic': uic, 'ref': ref, 'mode': MODES.get(emode, 'bus'), 'name': name, 'p': p,
                     'atlas_level': atlas_level, 'node': None, 'how': None, 'area': None, 'anchor': None,
                     'bearing': e[3] if len(e) > 3 else None}
                for c in shut:
                    if c['uic'] == uic and ref and kref in {key_of(r) for r in c['refs']}:
                        s['closed'] = c
                self.stops.append(s)
                if not self.extent.covers(pt):
                    s['how'] = 'outside the extent'
                    continue
                best = None
                for a, keys in zip(plats, plat_keys):
                    d = a['poly'].distance(pt)
                    same_ref = bool(ref) and kref in keys
                    if d > STOP_SEARCH or (emode != 't' and train_platform(a)) or (not same_ref and d > 12):
                        continue
                    if (a['uic'] and a['uic'] != uic and not same_ref) or (a['refs'] and ref and not same_ref):
                        continue
                    if (emode != 't' and not same_ref and a['refs'] and not ref) or (
                            atlas_level is not None and a['level'] is not None and abs(a['level'] - atlas_level) > 0.5 and not same_ref):
                        continue
                    rank = (0 if same_ref else 1, d)
                    if best is None or rank < best[0]:
                        best = (rank, a)
                if not best and ref:
                    far = [(a['poly'].distance(pt), a) for a, keys in zip(plats, plat_keys)
                           if kref in keys and not (emode != 't' and train_platform(a))
                           and (a['uic'] == uic or (not a['uic'] and a['tags'].get('name') == name)) and a['poly'].intersects(self.extent)]
                    if far:
                        d, a = min(far, key=lambda f: f[0])
                        best = ((0, d), a)
                        self.note('stops', f'{name} {ref} [{uic}]: ATLAS position ({p[0]:.0f}, {p[1]:.0f}) is {d:.0f} m '
                                           f'from the OSM platform {",".join(a["refs"])} ({a["src"][0]}); '
                                           'put on that platform, at its point nearest to the ATLAS position')
                if best:
                    s['area'] = best[1]
                elif atlas_level is None and ground:
                    wid, gi = min(ground, key=lambda g: dist(self.walk[g[0]]['pts'][g[1]], p))
                    if dist(self.walk[wid]['pts'][gi], p) <= 30:
                        s['anchor'] = self.walk[wid]['nodes'][gi]

    def place_stops(self):
        for s in self.stops:
            if (a := s['area']) is None or s['how']:
                continue
            q = _snap_in(a['poly'], Point(s['p']), -0.8)
            s['node'] = self.node(None, q.x, q.y, a['level'], stop=True)
            s['how'] = 'platform ' + ', '.join(a['src'])
            a.setdefault('stops', []).append(s['node'])

    def name_areas(self):
        named = []
        for w in self.ways.values():
            t = w['tags']
            if not w['dead'] and t.get('name'):
                if t.get('highway') in ('footway', 'pedestrian', 'corridor', 'path', 'steps') and not w['closed']:
                    named.append((LineString(w['pts']), parse_levels(t), t['name'], 'path'))
                elif t.get('place') in ('square', 'locality') and w['closed']:
                    named.append((Polygon(w['pts']), parse_levels(t), t['name'], 'place'))
        named += [(Point(n['xy']), parse_levels(n['tags']), n['tags']['name'], 'place')
                  for n in self.nodes.values() if n['tags'].get('name') and n['tags'].get('place') in ('square', 'locality')]
        for a in self.areas:
            if a['kind'] == 'platform' or a['name']:
                continue
            score = defaultdict(float)
            for geom, lv, name, what in named:
                if (lv and a['level'] not in lv) or (not lv and a['level'] != 0) or not geom.intersects(a['poly']):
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
            pt = Point(x, y)
            for a in self.areas:
                if a['kind'] != 'platform' and a['level'] == lvl and a['poly'].covers(pt):
                    a['name'] = name

    # -- 4b. across open areas
    def spine(self, poly):
        ext = Polygon(poly.exterior)
        if ext.length < 50 or ext.area / (ext.length / 2) > 18:
            return []
        boundary = ext.exterior
        try:
            vor = shapely.voronoi_polygons(MultiPoint([boundary.interpolate(d) for d in np.arange(0, boundary.length, 1.5)]), only_edges=True)
        except Exception:
            return []
        inside, adj = prep(ext), defaultdict(dict)
        for seg in getattr(vor, 'geoms', [vor]):
            c = list(seg.coords)
            if len(c) == 2 and inside.contains(seg) and boundary.distance(seg) >= 0.8:
                a, b = (round(c[0][0], 2), round(c[0][1], 2)), (round(c[1][0], 2), round(c[1][1], 2))
                adj[a][b] = adj[b][a] = seg.length
        if not adj:
            return []

        def far(src):
            seen, heap, last = {src: (0.0, None)}, [(0.0, src)], src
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

        best, left = None, set(adj)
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
        for a, b in zip(path, path[1:]):
            n = max(1, math.ceil(dist(a, b) / 10.0))
            out += [(a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n) for k in range(1, n + 1)]
        return out

    def mesh_areas(self):
        rooms_by_level, by_level = defaultdict(list), defaultdict(list)
        for r in self.rooms:
            rooms_by_level[r['level']].append(r['poly'])
        for i, (_, _, lvl) in enumerate(self.gn):
            by_level[lvl].append(i)
        pair = {(min(e['a'], e['b']), max(e['a'], e['b'])): e['len'] for e in self.edges if e['kind'] == 'walk'}
        self.area_nodes = []
        for ai, a in enumerate(self.areas):
            poly, lvl = a['poly'], a['level']
            if not poly.intersects(self.extent):
                continue
            free = poly
            if a['kind'] == 'floor' and rooms_by_level.get(lvl):
                cut = [r for r in rooms_by_level[lvl] if r.intersects(poly)]
                if cut and (parts := clean_polys(poly.difference(unary_union(cut).buffer(0.1)))):
                    free = parts[0] if len(parts) == 1 else MultiPolygon(parts)
            a['free'] = free
            reach, near, local = prep(free.buffer(0.25)), prep(free.buffer(0.2)), []
            minx, miny, maxx, maxy = free.bounds
            for i in ([i for i in range(len(self.gn)) if self.gn[i][2] == lvl] if a.get('square') else by_level.get(lvl, [])):
                x, y, _ = self.gn[i]
                if not (minx - 1 <= x <= maxx + 1 and miny - 1 <= y <= maxy + 1):
                    continue
                m = self.gmeta[i]
                on_ring = m.get('osm') in a['ids']
                if (m.get('float') and not on_ring and not a['float']) or (m.get('stop') and i not in a.get('stops', [])):
                    continue
                pt = Point(x, y)
                if on_ring or near.covers(pt):
                    local.append(i)
                    m['bare'] = False
                elif m.get('bare') and free.distance(pt) <= 3.0:
                    q = _snap_in(free, pt, -0.4)
                    door = self.node(None, q.x, q.y, lvl, helper=True)
                    self.edge(i, door, 'walk', outdoor=not a['indoor'], covered=a['covered'] and not a['indoor'])
                    local.append(door)
                    m['bare'] = False
            portals, inner = len(local), prep(free.buffer(-0.3))
            spine_ids = [self.node(None, p[0], p[1], lvl, helper=True, keep=True) if inner.covers(Point(p)) else None
                         for p in (self.spine(poly) if a['kind'] == 'platform' else ())]
            helpers = [i for i in spine_ids if i is not None]
            for part in getattr(free, 'geoms', [free]):
                simple = part.simplify(0.3, preserve_topology=True)
                if simple.is_empty or not isinstance(simple, Polygon):
                    continue
                simple = shapely.geometry.polygon.orient(simple, 1.0)
                for ring in [simple.exterior] + list(simple.interiors):
                    c = list(ring.coords)[:-1]
                    for k in range(len(c)):
                        p0, p1, p2 = c[k - 1], c[k], c[(k + 1) % len(c)]
                        if (p1[0] - p0[0]) * (p2[1] - p1[1]) - (p1[1] - p0[1]) * (p2[0] - p1[0]) >= -1e-9:
                            continue
                        d0, d2 = dist(p0, p1) or 1, dist(p2, p1) or 1
                        bx, by = (p0[0] - p1[0]) / d0 + (p2[0] - p1[0]) / d2, (p0[1] - p1[1]) / d0 + (p2[1] - p1[1]) / d2
                        bl = math.hypot(bx, by)
                        if bl >= 1e-6:
                            for off in (0.7, 0.35):
                                q = (p1[0] - bx / bl * off, p1[1] - by / bl * off)
                                if inner.covers(Point(q)):
                                    helpers.append(self.node(None, q[0], q[1], lvl, helper=True))
                                    break
            if a['kind'] != 'platform' and not helpers and portals < 2 and not a.get('stops'):
                self.area_nodes.append([])
                continue
            if not local and not helpers:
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
                if (e := self.edge(i, j, 'walk', d, **attrs)):
                    e.update(more)

            def add_spanner(items, **more):
                for d, i, j in items:
                    if j not in adj[i] and (d <= 0.05 or (not self.within(adj, i, j, SPANNER * d + 0.3)
                                                          and reach.covers(LineString([self.gn[i][:2], self.gn[j][:2]])))):
                        link(i, j, d, **more)

            kerbs = None
            if a.get('square'):
                sides = [s for b in self.areas if b is not a and b['kind'] == 'platform' and b['level'] == lvl
                         and poly.buffer(1.0).covers(b['poly']) if not (s := island_sides(b['poly'])).is_empty]
                kerbs = prep(unary_union(sides)) if sides else None
            for i, j in zip(spine_ids, spine_ids[1:]):
                if i is not None and j is not None and j not in adj[i]:
                    link(i, j, dist(self.gn[i], self.gn[j]))
            cands = sorted((d, local[u], local[v]) for u in range(len(local)) for v in range(u + 1, len(local))
                           if local[v] not in adj[local[u]] and (d := dist(self.gn[local[u]], self.gn[local[v]])) <= 250)
            if kerbs is not None:
                stepped = {(i, j) for d, i, j in cands
                           if d > 0.3 and kerbs.intersects(substring(LineString([self.gn[i][:2], self.gn[j][:2]]), 0.1, d - 0.1))}
                add_spanner([c for c in cands if (c[1], c[2]) not in stepped])
                cands = [c for c in cands if (c[1], c[2]) in stepped]
            made = len(self.edges)
            add_spanner(cands, **({'wheelchair': False} if kerbs is not None else {}))
            if kerbs is not None:
                self.note('squares', f'{a["name"] or a["src"][0]}: {len(stepped)} of the straight lines across it '
                                     f'cross the long side of a tram or bus island (a kerb); {len(self.edges) - made} '
                                     'of them were needed as links for walkers (wheelchair: false), the others '
                                     'are no shorter than the way round the ends of the islands')

    def within(self, adj, src, dst, limit):
        tx, ty = self.gn[dst][0], self.gn[dst][1]
        best = {src: 0.0}
        heap = [(math.hypot(self.gn[src][0] - tx, self.gn[src][1] - ty), 0.0, src)]
        while heap:
            _, d, u = heapq.heappop(heap)
            if u == dst:
                return True
            if d > best.get(u, 1e18):
                continue
            for v, w in adj[u].items():
                nd = d + w
                if nd < best.get(v, 1e18) and nd + (h := math.hypot(self.gn[v][0] - tx, self.gn[v][1] - ty)) <= limit:
                    best[v] = nd
                    heapq.heappush(heap, (nd + h, nd, v))
        return False

    # -- 6. one connected graph
    def components(self):
        dsu = _DSU(len(self.gn))
        for e in self.edges:
            dsu.union(e['a'], e['b'])
        return [dsu.find(i) for i in range(len(self.gn))]

    def _main_comp(self, stop_nodes):
        comp = self.components()
        count, size = Counter(comp[i] for i in stop_nodes), Counter(comp)
        return comp, max(size, key=lambda c: (count[c], size[c]))

    def connect(self):
        stop_nodes = [s['node'] for s in self.stops if s['node'] is not None]
        for _ in range(6):
            comp, main = self._main_comp(stop_nodes)
            lines = defaultdict(list)
            for k, e in enumerate(self.edges):
                if e['kind'] == 'walk' and comp[e['a']] == main and e['len'] > 0.01:
                    lines[self.gn[e['a']][2]].append(k)
            trees = {l: STRtree([LineString([self.gn[self.edges[k]['a']][:2], self.gn[self.edges[k]['b']][:2]])
                                 for k in ks]) for l, ks in lines.items()}
            linked, done = 0, set()
            for a in self.areas:
                nodes = [i for i in a.get('nodes', []) if comp[i] != main]
                if not nodes or a['level'] not in trees or not (a.get('stops') or a['kind'] == 'platform') or comp[nodes[0]] in done:
                    continue
                tree, ks = trees[a['level']], lines[a['level']]
                if tree.geometries[int(tree.nearest(a['poly']))].distance(a['poly']) > ISLAND_LINK:
                    continue
                _, j, i = min((tree.geometries[int(j2)].distance(Point(self.gn[i2][:2])), int(j2), i2)
                              for j2 in tree.query(a['poly'].buffer(ISLAND_LINK), predicate='intersects') for i2 in nodes)
                k, seg = ks[j], tree.geometries[j]
                on_seg = seg.interpolate(seg.project(Point(self.gn[i][:2])))
                m = self.split(k, (on_seg.x, on_seg.y))
                e = self.edges[k]
                self.edge(i, m, 'walk', outdoor=e.get('outdoor'), covered=e.get('covered'), inferred=True)
                self.note('inferred links', f'{a["kind"]} {",".join(a["refs"]) or a["name"] or ""} ({a["src"][0]}) at '
                          f'({self.gn[i][0]:.0f}, {self.gn[i][1]:.0f}) level {a["level"]:g}: no way mapped to it, '
                          f'linked to the nearest path {dist(self.gn[i], self.gn[m]):.1f} m away')
                done.add(comp[nodes[0]])
                linked += 1
            if not linked:
                break
        comp, main = self._main_comp(stop_nodes)
        self.main, self.comp = main, comp

        open_air = {n for e in self.edges if e.get('outdoor') for n in (e['a'], e['b'])}
        siblings, taken = defaultdict(list), {s['node'] for s in self.stops if s['node'] is not None}
        for s in self.stops:
            if s['node'] is not None and comp[s['node']] == main:
                siblings[s['uic']].append(self.gn[s['node']][2])
        for s in self.stops:
            if s['how'] == 'outside the extent' or (s['node'] is not None and comp[s['node']] == main):
                continue
            why = 'no OSM platform' if s['node'] is None else 'its OSM platform is not connected to any path'
            want = s['atlas_level']
            if want is None and siblings[s['uic']]:
                want = max(set(siblings[s['uic']]), key=siblings[s['uic']].count)
            slope_ok, sp_pt = s['atlas_level'] is None, Point(s['p'])

            def score(pt_xy, lv, is_out, sloped_ok):
                d = dist(pt_xy, s['p'])
                if want is not None and not (slope_ok and sloped_ok):
                    d += 40 * abs(lv - want)
                return d + (25 if s['atlas_level'] is None and not is_out else 0)

            best = min((score((x, y), lvl, i in open_air, not float(lvl).is_integer()), i)
                       for i, (x, y, lvl) in enumerate(self.gn)
                       if comp[i] == main and not self.gmeta[i].get('helper') and i not in taken
                       and (float(lvl).is_integer() or i in open_air))
            spot = None
            for k, e in enumerate(self.edges):
                a, b = self.gn[e['a']], self.gn[e['b']]
                if e['kind'] != 'walk' or comp[e['a']] != main or e['len'] < 6 or e.get('area') is not None \
                        or e.get('inferred') or not (float(a[2]).is_integer() or e.get('outdoor')):
                    continue
                seg = LineString([a[:2], b[:2]])
                q = seg.interpolate(seg.project(sp_pt))
                if min(dist((q.x, q.y), a), dist((q.x, q.y), b)) < 3:
                    continue
                d = score((q.x, q.y), a[2], e.get('outdoor'),
                          bool(e.get('outdoor')) and not (float(a[2]).is_integer() and float(b[2]).is_integer()))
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
        e = self.edges[k]
        a, b = e['a'], e['b']
        if dist(self.gn[a], p) < 0.3:
            return a
        if dist(self.gn[b], p) < 0.3:
            return b
        la, lb = self.gn[a][2], self.gn[b][2]
        t = dist(self.gn[a], p) / max(dist(self.gn[a], self.gn[b]), 0.01)
        m = self.node(None, p[0], p[1], la if la == lb else round(la + (lb - la) * t, 2))
        self.edges.append({**e, 'a': m, 'len': dist(self.gn[b], p)})
        e.update(b=m, len=dist(self.gn[a], p))
        return m

    def nearest_node(self, p, level, limit=60.0, only=None, tol=0.01):
        return min(((d, i) for i, (x, y, lvl) in enumerate(self.gn)
                    if self.comp[i] == self.main and abs(lvl - level) <= tol and not self.gmeta[i].get('helper')
                    and (not only or only(i)) and (d := dist((x, y), p)) <= limit), default=None)

    def add_entrances(self):
        self.entrances = []
        items = [(n, (x, y), float(lvl), 'config') for n, x, y, lvl in self.cfg.get('entrances', [])]
        for n in self.nodes.values():
            t = n['tags']
            if t.get('name') and (t.get('railway') in ('train_station_entrance', 'subway_entrance') or t.get('entrance')):
                lv = parse_levels(t)
                if self.extent.covers(Point(n['xy'])) and not any(dist(i[1], n['xy']) < 20 for i in items):
                    items.append((t['name'], n['xy'], lv[0] if lv else 0.0, f'node {n["id"]}'))
        for name, p, lvl, src in items:
            hit = self.nearest_node(p, lvl, 25.0)
            if not hit and (hit := self.nearest_node(p, lvl, 25.0, tol=0.95)):
                self.note('entrances', f'{name} ({src}): no path node on level {lvl:g} within 25 m; tied to the '
                                       f'end of the sloping path at level {self.gn[hit[1]][2]:g}')
            if not hit:
                self.note('entrances', f'{name} ({src}): no path node on level {lvl:g} within 25 m, left out')
                continue
            i = hit[1]
            self.gmeta[i]['keep'] = True
            self.entrances.append({'name': name, 'level': self.gn[i][2], 'xy': self.gn[i][:2], 'node': i, 'gap': hit[0]})

    def prune(self):
        comp, main = self.comp, self.main
        dropped = defaultdict(lambda: [0, 0.0, None])
        for e in self.edges:
            if comp[e['a']] != main:
                d = dropped[comp[e['a']]]
                d[0] += 1
                d[1] += e['len']
                d[2] = e
        for _, (_, length, e) in sorted(dropped.items(), key=lambda kv: -kv[1][1]):
            if length >= 15:
                x, y, lvl = self.gn[e['a']]
                levelled = e.get('way') and self.walk[e['way']]['lv']
                self.note('dropped parts (not connected to the stops)', f'{length:.0f} m around ({x:.0f}, {y:.0f}) level {lvl:g}'
                          + (f', e.g. way {e["way"]}' if e.get('way') else '') + (' [levelled]' if levelled else ''))
        self.edges = [e for e in self.edges if comp[e['a']] == main]
        deg = defaultdict(list)
        for k, e in enumerate(self.edges):
            deg[e['a']].append(k)
            deg[e['b']].append(k)
        keep = ({s['node'] for s in self.stops if s['node'] is not None}
                | {i for i, m in enumerate(self.gmeta) if m.get('keep') or m.get('lift') is not None or m.get('stop')})
        sig = lambda e: tuple(e.get(k) for k in ('kind', 'outdoor', 'covered', 'name', 'wheelchair', 'closed', 'oneway', 'way', 'area', 'inferred'))

        def joint(i):
            if i in keep or len(deg[i]) != 2:
                return True
            e1, e2 = self.edges[deg[i][0]], self.edges[deg[i][1]]
            return sig(e1) != sig(e2) or (bool(e1.get('oneway')) and (e1['b'] == i) == (e2['b'] == i))

        new_edges, seen = [], set()
        for k, e in enumerate(self.edges):
            if k in seen or not (joint(e['a']) or joint(e['b'])):
                continue
            for start in (e['a'], e['b']):
                if not joint(start) or k in seen:
                    continue
                chain, ks, cur, ek = [start], [], start, k
                while True:
                    seen.add(ek)
                    ks.append(ek)
                    ee = self.edges[ek]
                    cur = ee['b'] if ee['a'] == cur else ee['a']
                    chain.append(cur)
                    if joint(cur) or (ek := deg[cur][0] if deg[cur][1] == ek else deg[cur][1]) in seen:
                        break
                pts = [(self.gn[i][0], self.gn[i][1], self.z_of(self.gn[i][2])) for i in chain]
                idx = simplify_idx(pts, 0.2) if len(chain) > 2 else [0, len(chain) - 1]
                first, forward = self.edges[ks[0]], self.edges[ks[0]]['a'] == chain[0]
                for u, v in zip(idx, idx[1:]):
                    a, b = (chain[u], chain[v]) if forward else (chain[v], chain[u])
                    new_edges.append({**first, 'a': a, 'b': b, 'len': sum(self.edges[q]['len'] for q in ks[u:v])})
        new_edges += [e for k, e in enumerate(self.edges) if k not in seen]
        used = sorted({n for e in new_edges for n in (e['a'], e['b'])})
        remap = {old: new for new, old in enumerate(used)}
        self.gn, self.gmeta = [self.gn[i] for i in used], [self.gmeta[i] for i in used]
        best = {}
        for e in new_edges:
            e['a'], e['b'] = remap[e['a']], remap[e['b']]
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
        self.connectors = [c for c in self.connectors if (c['kind'] == 'elevator' and c['hub'] in remap) or c.get('way') in live_ways]

    # -- 7. things around the graph
    def add_pois(self):
        self.pois = []
        default_names = {'toilets': 'Toilets', 'lockers': 'Lockers', 'info': 'Information', 'meeting-point': 'Meeting point'}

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
            return 'meeting-point' if t.get('amenity') == 'meeting_point' else None

        seen, items = set(), []
        for e in list(self.nodes.values()) + [w for w in self.ways.values() if not w['dead']]:
            t = e['tags']
            if not (k := kind_of(t)) or no_entry(t):
                continue
            p = e['xy'] if 'xy' in e else ((c := (Polygon(e['pts']).representative_point() if e['closed'] else LineString(e['pts']).centroid)).x, c.y)
            lv = parse_levels(t)
            name = t.get('name') or (default_names[k] if k in default_names else ('Ticket machine' if t.get('vending') else 'Tickets'))
            items.append((k, name, p, lv[0] if lv else None, t.get('layer') not in (None, '0')))
        items += [(k, name, (x, y), float(lvl), False) for k, name, x, y, lvl in self.cfg.get('pois', [])]
        ground = [i for i in range(len(self.gn)) if not self.gmeta[i].get('float')] or list(range(len(self.gn)))
        for k, name, p, lvl, layered in items:
            if not self.extent.covers(Point(p)):
                continue
            if lvl is None:
                lvl = float(round(self.gn[min(range(len(self.gn)) if layered else ground, key=lambda i: dist(self.gn[i], p))][2]))
            key = (k, round(p[0] / 3), round(p[1] / 3), lvl)
            if key not in seen:
                seen.add(key)
                self.pois.append({'kind': k, 'name': name, 'level': int(lvl) if float(lvl).is_integer() else lvl,
                                  'xy': [round(p[0], 2), round(p[1], 2)]})

    def add_tracks(self):
        self.tracks = []
        plats = [a for a in self.areas if a['kind'] == 'platform' and a['refs']]
        for a in plats:
            a['keys'] = {key_of(r) for r in a['refs']}
        levels = self.rail_levels(final=True)
        for w in self.ways.values():
            t = w['tags']
            if w['dead'] or t.get('railway') not in RAILWAYS:
                continue
            level, line = levels[w['id']], LineString(w['pts']).intersection(self.extent)
            for part in getattr(line, 'geoms', [line]):
                if part.geom_type != 'LineString' or part.length < 2:
                    continue
                tr = {'level': int(level) if float(level).is_integer() else level,
                      'line': [[round(x, 2), round(y, 2)] for x, y in part.simplify(0.25).coords]}
                if (ref := t.get('railway:track_ref')) and any(key_of(ref) in a['keys'] and a['poly'].distance(part) < 6 for a in plats):
                    tr['ref'] = ref
                if t.get('railway') != 'rail':
                    tr['kind'] = t['railway']
                self.tracks.append(tr)

    def ground_z(self, p):
        best = min(((dist((x, y), p), lvl) for i, (x, y, lvl) in enumerate(self.gn)
                    if not (self.gmeta[i].get('float') or self.gmeta[i].get('off') or self.gmeta[i].get('helper'))
                    and 'osm' in self.gmeta[i]), default=None)
        return self.z_of(best[1]) if best and best[0] < 120 else 0.0

    def add_shell(self):
        self.shell = []
        outlines = [(p, t, s) for p, t, s in self.buildings if 'building' in t and not t.get('_deck')]
        parts = [(p, t, s) for p, t, s in self.buildings if 'building:part' in t and 'building' not in t]
        part_tree = STRtree([p.representative_point() for p, _, _ in parts]) if parts else None
        levelled = [a for a in self.areas if a.get('nodes')]
        todo = [(p, t, s) for p, t, s in outlines
                if not (part_tree is not None and t.get('building') != 'roof' and len(part_tree.query(p, predicate='contains')) > 0)]
        for p, t, _ in todo + parts + [(p, t, s) for p, t, s in self.buildings if t.get('_deck')]:
            if not p.intersects(self.extent) or p.area < 6:
                continue
            c, lv = p.representative_point(), parse_levels(t)
            height, floors = num(t.get('height')), num(t.get('building:levels'))
            given = next((d for d in self.cfg.get('decks', []) if p.covers(Point(d[0], d[1]))), None) if t.get('_deck') else None
            if given:
                top, t, kind, base = given[2], dict(t, name=given[3]), 'deck', given[2] - 2.0
                p = p.intersection(self.extent.buffer(15))
            elif t.get('_deck'):
                if lv:
                    top = self.z_of(lv[0])
                else:
                    on = [self.gn[i][2] for i in range(len(self.gn)) if self.gmeta[i].get('float') and p.covers(Point(self.gn[i][:2]))]
                    if not on:
                        continue
                    top = self.z_of(sorted(on)[len(on) // 2])
                kind, base = 'deck', top - 1.0
            elif t.get('building') == 'roof' or t.get('building:part') == 'roof':
                under = [a['level'] for a in levelled if a['poly'].intersects(p) and a['kind'] != 'plaza']
                ground = self.z_of(max(under)) if under else (self.z_of(lv[0]) if lv else self.ground_z((c.x, c.y)))
                top, kind = ground + (height or 5.0), 'roof'
                base = top - 0.4
            else:
                ground = self.z_of(lv[0]) if lv else self.ground_z((c.x, c.y))
                base = ground + (num(t.get('building:min_level')) * 3.2 if num(t.get('building:min_level')) else (num(t.get('min_height'), 0.0) or 0.0))
                top = ground + (height or (floors * 3.2 + (num(t.get('roof:levels'), 0.0) or 0.0) * 2.0 + 0.5 if floors else (4.0 if p.area < 40 else 12.0)))
                kind = 'building'
            if top > base:
                for q in ([r for g in clean_polys(p) for r in tidy(g, 0.5)] if given else tidy(p, 0.5)):
                    item = _poly_item(q, kind=kind, base=round(base, 1), top=round(top, 1))
                    if t.get('name'):
                        item['name'] = t['name']
                    self.shell.append(item)

    # -- 8. check and emit
    def model(self):
        used_levels = sorted({int(l) for _, _, l in self.gn if float(l).is_integer()}
                             | {int(a['level']) for a in self.areas if a.get('nodes')
                                and any(self.gkey.get((n, a['level'])) is not None for n in a['ids'])})
        names = self.cfg['levels']
        levels = [{'id': l, 'z': round(self.z_of(l), 2), 'name': names[l][1] if l in names else f'Level {l}'} for l in used_levels]
        lo, hi, areas, live = used_levels[0], used_levels[-1], [], self.extent.buffer(1)
        for a in self.areas:
            if not a['poly'].intersects(self.extent) or not (lo <= a['level'] <= hi):
                continue
            if not a.get('nodes') and a['kind'] != 'platform' and not any(self.gkey.get((n, a['level'])) is not None for n in a['ids']):
                continue
            shut = next((self.shut(s['closed']) for s in self.stops if s.get('area') is a and s.get('closed') and s['closed'].get('whole')), None)
            for q in tidy(a['poly'] if live.contains(a['poly']) else a['poly'].intersection(live)):
                item = _poly_item(q, level=int(a['level']), kind=a['kind'])
                if a['kind'] == 'platform':
                    item['refs'] = a['refs']
                if a['name']:
                    item['name'] = a['name']
                if shut:
                    item['closed'] = shut
                areas.append(item)
        for r in self.rooms:
            if not r['poly'].intersects(self.extent) or not (lo <= r['level'] <= hi) or not float(r['level']).is_integer():
                continue
            t = r['tags']
            name = t.get('name') or (t.get('shop') or t.get('amenity') or '').replace('_', ' ')
            for q in tidy(r['poly']):
                item = _poly_item(q, level=int(r['level']), kind='room', height=3)
                if name and name != 'yes':
                    item['name'] = name
                areas.append(item)

        nodes = [[round(x, 2), round(y, 2), _lvl(l)] for x, y, l in self.gn]
        edges, steep, short, steps = [], [], set(), []
        for e in self.edges:
            o = {'a': e['a'], 'b': e['b'], 'kind': e['kind'], 'len': round(e['len'], 2),
                 **{k: True for k in ('oneway', 'outdoor', 'covered', 'inferred') if e.get(k)}}
            if e.get('closed'):
                o['closed'] = e['closed']
            rise = abs(self.z_of(self.gn[e['a']][2]) - self.z_of(self.gn[e['b']][2]))
            if e['kind'] in ('walk', 'ramp') and rise > 0.5 and rise > STEEPEST_PATH * max(e['len'], 0.3):
                a, b = self.gn[e['a']], self.gn[e['b']]
                self.note('paths steeper than stairs (taken as steps)', f'{e["kind"]} at ({a[0]:.0f}, {a[1]:.0f}), levels {a[2]:g} to {b[2]:g}: '
                          f'{rise:.1f} m over {e["len"]:.1f} m' + (f', way {e["way"]}' if e.get('way') else ''))
                o['kind'] = e['kind'] = 'stairs'
                steps.append({'kind': 'stairs', 'line': [[round(a[0], 2), round(a[1], 2), _lvl(a[2])],
                                                         [round(b[0], 2), round(b[1], 2), _lvl(b[2])]], 'width': 1.5, '_way': e.get('way')})
            if e['kind'] == 'ramp' or (e['kind'] == 'walk' and rise > 0.005):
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
                self.note('steep slopes (not step-free)', f'{o["len"]:.0f} m at {o["incline"] * 100:.0f} % at ({a[0]:.0f}, {a[1]:.0f}), '
                          f'levels {a[2]:g} to {self.gn[e["b"]][2]:g}' + (f', way {e["way"]}' if e.get('way') else ''))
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
                continue
            o = {'kind': c['kind'], 'line': [[x, y, _lvl(l)] for x, y, l in c['line']], 'width': c['width'],
                 **{k: c[k] for k in ('oneway', 'closed') if c.get(k)}, '_way': c.get('way')}
            rise, run = abs(self.z_of(c['line'][0][2]) - self.z_of(c['line'][-1][2])), line_len(c['line'])
            if c['kind'] == 'escalator' and len(c['line']) == 2 and rise > 1 and run < rise / math.tan(math.radians(35)):
                (x0, y0, l0), (x1, y1, l1) = c['line']
                grow = (rise / math.tan(math.radians(30)) - run) / 2 / max(run, 0.1)
                ends = [[x0 - (x1 - x0) * grow, y0 - (y1 - y0) * grow, l0], [x1 + (x1 - x0) * grow, y1 + (y1 - y0) * grow, l1]]
                if any(r['level'] == q[2] and r['poly'].covers(Point(q[0], q[1])) for q in ends for r in self.rooms):
                    self.note('escalators drawn steeper than 35 degrees', f'way {c.get("way")} at ({x0:.0f}, {y0:.0f}): '
                              f'{run:.1f} m for {rise:.1f} m; left, a longer line would run into a room')
                else:
                    o['line'] = [[round(q[0], 2), round(q[1], 2), _lvl(q[2])] for q in ends]
                    self.note('escalators drawn steeper than 35 degrees', f'way {c.get("way")} at ({x0:.0f}, {y0:.0f}): '
                              f'{run:.1f} m for {rise:.1f} m in OSM; drawn {line_len(ends):.1f} m long (30 degrees)')
            connectors.append(o)
        connectors += steps
        stops = []
        for s in self.stops:
            if s['node'] is not None:
                x, y, l = self.gn[s['node']]
                st = {'uic': s['uic'], 'ref': s['ref'], 'mode': s['mode'], 'name': s['name'], 'level': _lvl(l),
                      'xy': [round(x, 2), round(y, 2)], 'node': s['node']}
                if s.get('closed') and self.shut(s['closed']):
                    st['closed'] = self.shut(s['closed'])
                if s.get('closed') and s['closed'].get('remark'):
                    st['note'] = s['closed']['remark']
                stops.append(st)
        entrances = [{'name': e['name'], 'level': _lvl(self.gn[e['node']][2]),
                      'xy': [round(v, 2) for v in self.gn[e['node']][:2]], 'node': e['node']} for e in self.entrances]
        xs = [n[0] for n in nodes] + [p[0] for a in areas for p in a['ring']]
        ys = [n[1] for n in nodes] + [p[1] for a in areas for p in a['ring']]
        return {
            'key': self.key, 'name': self.cfg['name'], 'built': datetime.date.today().isoformat(),
            'attribution': ['© OpenStreetMap contributors', 'opentransportdata.swiss'] + self.credits,
            'origin': [self.lon0, self.lat0],
            'bbox': [round(min(xs), 2), round(min(ys), 2), round(max(xs), 2), round(max(ys), 2)],
            'uics': sorted({s['uic'] for s in stops}), 'levels': levels, 'areas': areas, 'connectors': connectors,
            'shell': [p for p in self.shell if p['kind'] != 'deck' or p['top'] >= levels[0]['z'] - 0.5],
            'tracks': [t for t in self.tracks if lo <= t['level'] <= hi],
            'stops': stops, 'sectors': [], 'entrances': entrances, 'pois': self.pois,
            'graph': {'nodes': nodes, 'edges': edges},
        }

    # -- 7b. layers and what hangs on them
    def enrich(self, model):
        N, E = model['graph']['nodes'], model['graph']['edges']
        lo, hi = model['levels'][0]['id'], model['levels'][-1]['id']
        live = lambda a: [self.remap[i] for i in a.get('nodes', []) if i in self.remap]

        stops, seen, merged = [], {}, 0
        for st in self.stops:
            if st['node'] is None:
                continue
            x, y, l = self.gn[st['node']]
            a = st.get('area')
            along = live(a) if a is not None and str(st['how']).startswith('platform') else []
            gap = dist((x, y), st['p'])
            item = {'uic': st['uic'], 'ref': st['ref'], 'mode': st['mode'], 'name': st['name'], 'level': _lvl(l),
                    'xy': [round(x, 2), round(y, 2)], 'node': st['node'], 'nodes': sorted(set(along) | {st['node']})}
            for su, sname, sx, sy, _ in self.cfg.get('stop_areas', []):
                if su == st['uic'] and sname in (st['ref'], st['name']):
                    pt = Point(sx, sy)
                    for ar in self.areas:
                        if ar['kind'] == 'platform' and ar['poly'].buffer(0.5).contains(pt):
                            item['nodes'] = sorted(set(item['nodes']) | set(live(ar)))
            if not st['ref']:
                item['at'] = [round(st['p'][0], 2), round(st['p'][1], 2)]
            if st.get('closed') and self.shut(st['closed']):
                item['closed'] = self.shut(st['closed'])
            if st.get('closed') and st['closed'].get('remark'):
                item['note'] = st['closed']['remark']
            key = (st['uic'], key_of(st['ref'])) if st['ref'] else None
            if key in seen:
                first, best = seen[key]
                first['nodes'] = sorted(set(first['nodes']) | set(item['nodes']))
                if gap < best - 0.01:
                    first.update(level=item['level'], xy=item['xy'], node=item['node'])
                    seen[key] = (first, gap)
                merged += 1
                continue
            if key:
                seen[key] = (item, gap)
            item['_p'], item['_bearing'] = st['p'], st.get('bearing')
            stops.append(item)
        used = set()
        for item in stops:
            if item['node'] in used and (free := [i for i in item['nodes'] if i not in used]):
                i = min(free, key=lambda i: dist(N[i], item['_p']))
                item.update(node=i, xy=[N[i][0], N[i][1]], level=N[i][2])
                self.note('stops', f'{item["name"]} {item["ref"]}: its point was taken by another stop, moved along the platform to ({N[i][0]:.0f}, {N[i][1]:.0f})')
            used.add(item['node'])
        winds = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west']
        groups = defaultdict(list)
        for item in stops:
            if not item['ref']:
                groups[item['uic']].append(item)
        for items in groups.values():
            if len(items) < 2:
                continue
            cx, cy = sum(i['xy'][0] for i in items) / len(items), sum(i['xy'][1] for i in items) / len(items)
            names = [f'{i["name"]} (towards {winds[int((i["_bearing"] % 360 + 22.5) // 45) % 8]})' if i['_bearing'] is not None else
                     f'{i["name"]} ({("east" if i["xy"][0] > cx else "west") if abs(i["xy"][0] - cx) > abs(i["xy"][1] - cy) else ("north" if i["xy"][1] > cy else "south")} side)'
                     for i in items]
            if len(set(names)) == len(names):
                for i, n in zip(items, names):
                    i['name'] = n
        for x, y, name, mode in self.cfg.get('stop_names', []):
            near = [i for i in stops if not i['ref'] and dist(i['xy'], (x, y)) <= 10]
            if len(near) == 1:
                near[0].update(name=name, mode=mode)
            else:
                self.note('config', f'stop_names [{x}, {y}, {name}]: {len(near)} stops without a number within 10 m, not used')
        for item in stops:
            item.pop('_p')
            item.pop('_bearing')
        if merged:
            self.note('stops', f'{merged} ATLAS points merged into the stop of the same number ({len(self.stops) - merged} stops in the model)')
        model['stops'] = stops

        for a in self.areas:
            c = next((self.shut(st['closed']) for st in self.stops if st.get('area') is a and st.get('closed') and st['closed'].get('whole')), None)
            if not c:
                continue
            on, zone = set(live(a)), prep(a['poly'].buffer(4))
            on |= {i for i, m in enumerate(self.gmeta) if m.get('lift') is not None and N[i][2] == a['level'] and zone.covers(Point(N[i][:2]))}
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
                if cn.get('_way') in ways or (cn['kind'] == 'elevator' and (round(cn['xy'][0], 1), round(cn['xy'][1], 1)) in lifts):
                    cn.setdefault('closed', c)
                    n += 1
            self.note('closures', f'platform {",".join(a["refs"])}: closed {c}; with it {n} connectors ({len(ways)} stairs / escalators / ramps, {len(lifts)} lifts)')
        for x, y, name in self.cfg.get('exit_names', []):
            hit = [o for o in E if o['kind'] != 'walk' and min(dist(N[o['a']], (x, y)), dist(N[o['b']], (x, y))) <= 8]
            for o in hit:
                o['name'] = name
            self.note('exits', f'{name}: {len(hit)} stairs / escalator / lift edges within 8 m of ({x}, {y}) named ({", ".join(sorted({o["kind"] for o in hit})) or "none found"})')
        notices = [{k: n[k] for k in ('text', 'from', 'until') if n.get(k)} for n in self.cfg.get('notices', []) if not n.get('until') or n['until'] > self.today]
        if notices:
            model['notices'] = notices

        have = defaultdict(list)
        for a in model['areas']:
            if a['kind'] != 'room':
                have[a['level']] += clean_polys(Polygon(a['ring'], a.get('holes')))
        derived = []
        for poly, t, _ in self.buildings:
            lv = parse_levels(t)
            if t.get('_deck') and lv and float(lv[0]).is_integer() and lo <= lv[0] <= hi and lv[0] != 0 \
                    and poly.intersects(self.extent) and t.get('man_made') != 'bridge':
                derived.append((int(lv[0]), poly, 'plaza', ''))
                have[int(lv[0])].append(poly)
        for L in [l['id'] for l in model['levels']]:
            under = unary_union(have[L]) if have[L] else None
            cover = prep(under.buffer(0.6)) if under is not None else None
            lines = [(line, bool(o.get('outdoor')), o.get('name', '')) for o in E
                     if o['kind'] == 'walk' and N[o['a']][2] == L and N[o['b']][2] == L and o['len'] >= 0.5
                     and not (L == 0 and o.get('outdoor'))
                     and (line := LineString([N[o['a']][:2], N[o['b']][:2]]))
                     and (cover is None or not cover.covers(line))]
            if not lines:
                continue
            u = unary_union([l.buffer(2.0, cap_style=2, join_style=2) for l, _, _ in lines]).buffer(1.5, join_style=2).buffer(-1.5, join_style=2)
            if under is not None:
                u = u.difference(under)
            for q in clean_polys(u, 10):
                qbuf = prep(q.buffer(0.5))
                inside = [(l.length, out, name) for l, out, name in lines if qbuf.covers(l)]
                total = sum(i[0] for i in inside) or 1.0
                names = defaultdict(float)
                for length, _, name in inside:
                    names[name] += length
                name = max(names, key=names.get) if names else ''
                derived.append((L, q, 'plaza' if sum(i[0] for i in inside if i[1]) > 0.5 * total else 'floor',
                                name if names.get(name, 0) > 0.5 * total else ''))
        count = Counter()
        for L, poly, kind, name in derived:
            for x, y, lv_, given in self.cfg.get('area_names', []):
                if lv_ == L and poly.distance(Point(x, y)) <= 6:
                    name = given
            for q in tidy(poly.intersection(self.extent.buffer(1)), 0.4):
                item = _poly_item(q, level=L, kind=kind, derived=True)
                if name:
                    item['name'] = name
                model['areas'].append(item)
                count[L] += 1
        if count:
            self.note('floors derived from paths', ', '.join(f'level {l}: {n}' for l, n in sorted(count.items())))

        plats, sbb = [a for a in self.areas if a['kind'] == 'platform' and a.get('keys')], ['data.sbb.ch']
        if (sectors := self.data('sectors.json', sbb)):
            out, moved, lost = [], 0, []
            for sc in sectors:
                pt = Point(sc['xy'])
                near = [(a['poly'].distance(pt), a) for a in plats if key_of(sc['ref']) in a['keys']]
                item = {'ref': sc['ref'], 'name': sc['name'], 'xy': [round(v, 2) for v in sc['xy']]}
                if not near:
                    lost.append(f'{sc["ref"]}{sc["name"]}')
                    continue
                d, a = min(near, key=lambda n: n[0])
                if d > 0.5:
                    q = _snap_in(a['poly'], pt, -0.8)
                    item['xy'] = [round(q.x, 2), round(q.y, 2)]
                    moved += 1
                    if d > 15:
                        lost.append(f'{sc["ref"]}{sc["name"]} ({d:.0f} m off the platform polygon, snapped to its end)')
                if (nodes := live(a)):
                    i = min(nodes, key=lambda i: dist(N[i], item['xy']))
                    if dist(N[i], item['xy']) <= 20:
                        item['node'] = i
                out.append(item)
            model['sectors'] = out
            order = defaultdict(list)
            for item in out:
                order[item['ref']].append(item)
            wrong = [ref for ref, items in order.items() if [i['name'] for i in sorted(items, key=lambda i: -i['xy'][0])] != sorted(i['name'] for i in items)]
            self.note('layers', f'sectors: {len(out)} of {len(sectors)}, {moved} moved onto their platform; letters run '
                                f'from A in the east westwards on {len(order) - len(wrong)} of {len(order)} tracks'
                      + (f' (not on {", ".join(wrong)})' if wrong else '') + (f'; problems: {"; ".join(lost)}' if lost else ''))
        if (spans := self.data('spans.json', sbb)):
            model['sectorSpans'] = [{'ref': ref, 'name': sp['name'], 'a': [round(v, 2) for v in sp['a']],
                                     'b': [round(v, 2) for v in sp['b']]} for ref, track in spans.items() for sp in track['sectors']]
            kerbs = self.data('platform_edges.geojson', sbb)
            lines = {key_of(f['properties']['ref']): LineString([self.xy(c[0], c[1]) for c in f['geometry']['coordinates']])
                     for f in (kerbs or {}).get('features', [])}
            bent = 0
            for sp in model['sectorSpans']:
                kerb = lines.get(key_of(sp['ref']))
                if kerb is None or max(kerb.distance(Point(sp['a'])), kerb.distance(Point(sp['b']))) > 3:
                    continue
                part = substring(kerb, *sorted((kerb.project(Point(sp['a'])), kerb.project(Point(sp['b']))))).simplify(0.3)
                if part.geom_type == 'LineString' and len(part.coords) > 2:
                    pts = [[round(x, 2), round(y, 2)] for x, y in part.coords]
                    sp['line'] = pts if dist(pts[0], sp['a']) <= dist(pts[-1], sp['a']) else pts[::-1]
                    bent += 1
            self.note('layers', f'sector spans: {len(model["sectorSpans"])}, {bent} of them with the kerb line between their ends (curved platform)')
        props = []
        track_level = {key_of(s['ref']): s['level'] for s in model['stops'] if s['mode'] == 'train' and s.get('ref')}
        levels_seen = list(track_level.values())
        main = max(set(levels_seen), key=lambda l: (levels_seen.count(l), -abs(l), -l)) if levels_seen else 0
        for b in self.data('boards.json', sbb) or []:
            name = '|'.join(dict.fromkeys(x for x in ((b.get('front') or '').strip('- '), (b.get('back') or '').strip('- ')) if x))
            item = {'kind': 'sector-sign', 'xy': [round(v, 1) for v in b['xy']],
                    'level': track_level.get(key_of(b.get('ref') or ''), main), 'mount': 'hang' if b.get('hanging') else 'stand'}
            if b.get('ref'):
                item['ref'] = b['ref']
            if name:
                item['name'] = name
            if (track := (spans or {}).get(b.get('ref') or '', {}).get('sectors', [])):
                sp = min(track, key=lambda sp: LineString([sp['a'], sp['b']]).distance(Point(b['xy'])))
                item['heading'] = round(math.degrees(math.atan2(sp['b'][0] - sp['a'][0], sp['b'][1] - sp['a'][1])) % 360)
            props.append(item)
        walk = [(Polygon(a['ring'], a.get('holes')), a['level'], a['kind']) for a in model['areas'] if a['kind'] != 'room']
        levels_here = {l['id'] for l in model['levels']}
        dropped = unmodelled = doubted = 0
        for f in self.data('furniture.json', sbb) or []:
            pt = Point(f['xy'])
            on = [l for poly, l, k in walk if k == 'platform' and l == main and poly.covers(pt)]
            near = sorted((poly.distance(pt), abs(l), l) for poly, l, _ in walk)
            given, section = f.get('level'), f.get('level_from') == 'sbb_section'
            hung = section and (f.get('mounting') or '').startswith(('BA-Dach', 'FS-'))
            if given is not None and not section:
                if given not in levels_here:
                    unmodelled += 1
                    continue
                level = given
            elif given is not None and not hung and given in levels_here \
                    and min((poly.distance(pt) for poly, l, _ in walk if l == given), default=1e9) <= 15:
                level = given
            elif hung and any(d <= 15 for d, _, _ in near):
                level = max(l for d, _, l in near if d <= 15)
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
        props += [{'kind': 'meeting-point', 'xy': [round(v, 1) for v in poi['xy']], 'level': poi['level'], 'name': poi['name']}
                  for poi in model['pois'] if poi['kind'] == 'meeting-point']
        if props:
            model['props'] = props
            kinds = Counter(item['kind'] for item in props)
            self.note('layers', 'props: ' + ', '.join(f'{n} {k}' for k, n in sorted(kinds.items()))
                      + (f'; {dropped} pieces of furniture not near any walkable area, left out' if dropped else '')
                      + (f'; {doubted} not on the floor of their SBB section (placed by the model)' if doubted else '')
                      + (f'; {unmodelled} on a floor the model does not have, left out' if unmodelled else ''))

        if (mesh := self.data('shell_mesh.json', ['© swisstopo'])):
            floor, out, cover = self.cfg.get('mesh_floor', -1.0), [], []
            for st in mesh['structures']:
                v, tri, index, pos, idx = st['verts'], st['tris'], {}, [], []
                for k in range(0, len(tri), 3):
                    if max(v[3 * tri[k] + 2], v[3 * tri[k + 1] + 2], v[3 * tri[k + 2] + 2]) <= floor:
                        continue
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
                              or (sp := Polygon(sh['ring']).buffer(0)).intersection(under).area < 0.5 * max(sp.area, 0.1)]
            self.note('layers', f'shellMesh: {len(out)} structures, {sum(len(o["indices"]) for o in out) // 3} triangles (clipped at {floor:g} m); '
                                f'{before - len(model["shell"])} OSM prisms under them left out, {len(model["shell"])} kept')

        if (prisms := self.data('shell.geojson', ['© swisstopo'])):
            n, b_polys = 0, [(sh, Polygon(sh['ring']).buffer(0)) for sh in model['shell'] if sh['kind'] == 'building']
            for f in prisms['features']:
                geo = f['geometry']
                rings = [geo['coordinates']] if geo['type'] == 'Polygon' else geo['coordinates']
                theirs = unary_union([q for r in rings for q in clean_polys(Polygon([self.xy(c[0], c[1]) for c in r[0]]))])
                top, base = f['properties'].get('top'), f['properties'].get('base')
                if theirs.is_empty or top is None or base is None or top <= base:
                    continue
                for sh, ours in b_polys:
                    inter = ours.intersection(theirs).area
                    if inter >= 0.6 * max(ours.area, 0.1) or inter >= 0.6 * theirs.area:
                        sh['base'], sh['top'] = round(max(base, -1.0), 1), round(top, 1)
                        n += 1
            self.note('layers', f'heights of {n} shell buildings taken from swissBUILDINGS3D (shell.geojson)')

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
                          f'{min(min(N[o["a"]][2], N[o["b"]][2]) for o in es):g} to {max(max(N[o["a"]][2], N[o["b"]][2]) for o in es):g}, '
                          f'{sum(o["len"] for o in es):.0f} m'
                          + (' (leaves the model)' if wid in self.walk and not all(self.extent.covers(Point(q)) for q in self.walk[wid]['pts']) else ''))
        for c in model['connectors']:
            if c['kind'] != 'elevator' and c.get('_way') not in ways:
                self.note('drawn connectors without an edge', f'{c["kind"]} way {c.get("_way")}')
            if c['kind'] == 'ramp':
                length, rise = line_len(c['line']), abs(self.z_of(c['line'][0][2]) - self.z_of(c['line'][-1][2]))
                self.note('built ramps (length along the path, rise, slope)',
                          f'way {c.get("_way")} at ({c["line"][0][0]:.0f}, {c["line"][0][1]:.0f}), levels '
                          f'{c["line"][0][2]:g} to {c["line"][-1][2]:g}: {length:.0f} m, {rise:.1f} m, {100 * rise / max(length, 0.3):.1f} %')
            c.pop('_way', None)
            c.pop('_hub', None)
        model['attribution'] = ['© OpenStreetMap contributors', 'opentransportdata.swiss'] + self.credits

    def validate(self, model):
        g = model['graph']
        n = len(g['nodes'])
        adj, rev, und = [[] for _ in range(n)], [[] for _ in range(n)], [[] for _ in range(n)]
        for e in g['edges']:
            adj[e['a']].append((e['b'], e))
            rev[e['b']].append((e['a'], e))
            und[e['a']].append(e['b'])
            und[e['b']].append(e['a'])
            if not e.get('oneway'):
                adj[e['b']].append((e['a'], e))
                rev[e['a']].append((e['b'], e))

        def reach(src, ok=lambda e: True, graph=adj):
            seen, stack = {src}, [src]
            while stack:
                u = stack.pop()
                for v, e in graph[u]:
                    if v not in seen and ok(e):
                        seen.add(v)
                        stack.append(v)
            return seen

        ends = [s['node'] for s in model['stops']] + [e['node'] for e in model['entrances']]
        src = model['entrances'][0]['node'] if model['entrances'] else (ends[0] if ends else 0)
        fwd, back = reach(src), reach(src, graph=rev)
        bad = [i for i in ends if i not in fwd or i not in back]
        out = [f'connected: {len(ends) - len(bad)} of {len(ends)} stops and entrances reach each other '
               '(both ways, respecting one-way escalators)' + (f'; NOT connected: nodes {bad}' if bad else '')]
        step_free = reach(src, lambda e: e['kind'] not in ('stairs', 'escalator') and e.get('wheelchair') is not False)
        no_stairs = reach(src, lambda e: e['kind'] != 'stairs')
        missing = [s for s in model['stops'] if s['node'] not in step_free]
        out.append(f'step-free from "{model["entrances"][0]["name"] if model["entrances"] else "first stop"}" '
                   f'(no stairs, no escalators, no wheelchair=no): {len(model["stops"]) - len(missing)} of {len(model["stops"])} stops')
        for s in missing:
            out.append(f'    not step-free: {s["name"]} {s["ref"] or "(no ref)"} [{s["uic"]}] level {s["level"]}'
                       + ('' if s['node'] in no_stairs else ' (stairs only, not even an escalator)'))
        per = defaultdict(Counter)
        for _, _, l in g['nodes']:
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
        kinds = Counter()
        for e in g['edges']:
            kinds[e['kind']] += 1
            la, lb = g['nodes'][e['a']][2], g['nodes'][e['b']][2]
            if e['kind'] == 'walk' and la != lb and (not e.get('outdoor') or (float(la).is_integer() and float(lb).is_integer())):
                out.append(f'    BUG: walk edge between levels {e}')
        out.append('edges: ' + ', '.join(f'{v} {k}' for k, v in sorted(kinds.items())))
        out.append('ways off the train platforms:')
        for a in sorted((a for a in self.areas if a['kind'] == 'platform' and a.get('nodes') and any(r.isdigit() for r in a['refs'])),
                        key=lambda a: min(int(r) for r in a['refs'] if r.isdigit())):
            zone = prep(a['poly'].buffer(4))
            start = [self.remap[i] for i in a['nodes'] if i in self.remap]
            seen, stack, off = set(start), list(start), Counter()
            while stack:
                u = stack.pop()
                for v, e in adj[u]:
                    if e['kind'] == 'walk':
                        if v not in seen and zone.covers(Point(g['nodes'][v][:2])):
                            seen.add(v)
                            stack.append(v)
                    elif e['a'] == u or not e.get('oneway'):
                        off['lift' if e['kind'] == 'elevator' else f'{e["kind"]} {"up" if g["nodes"][v][2] > g["nodes"][u][2] else "down"}'] += 1
            out.append(f'    {"/".join(a["refs"]):>6} (level {a["level"]:g}): '
                       + (', '.join(f'{v} {k}' for k, v in sorted(off.items()))
                          or 'only a walk link (the stairs and ramps are further than 4 m from the platform)'))
        out.append('connectors: ' + ', '.join(f'{v} {k}' for k, v in sorted(Counter(c['kind'] for c in model['connectors']).items())))
        special, dead = set(ends), 0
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
            if a['kind'] == 'platform' and a['poly'].intersects(self.extent) and a.get('nodes') and not any(i in self.remap for i in a['nodes']):
                self.note('platforms without access', f'{",".join(a["refs"]) or a["name"]} ({a["src"][0]}) level {a["level"]:g}')
        return out

    def run(self):
        t0 = time.time()
        for fn in (self.read, self.collect, self.match_stops, self.solve_levels):
            fn()
        if self.repair_crossings():
            self.solve_levels()
        for fn in (self.name_areas, self.build_graph, self.add_links, self.place_stops, self.mesh_areas,
                   self.finish_lifts, self.connect, self.add_entrances, self.prune, self.add_pois, self.add_tracks, self.add_shell):
            fn()
        model = self.model()
        self.enrich(model)
        report = self.validate(model)
        self.seconds = time.time() - t0
        return model, report


def main():
    ap = argparse.ArgumentParser(description='Build the 3D station models in stations3d/.')
    ap.add_argument('keys', nargs='*', help='stations to build (default: all): ' + ', '.join(STATIONS))
    ap.add_argument('--refresh', action='store_true', help='read OpenStreetMap from the extract again')
    ap.add_argument('--pbf', help='the extract of Switzerland (default: as tools/osm_pbf.py finds it)')
    ap.add_argument('--osm', help='use this Overpass-format JSON file (only with one station)')
    ap.add_argument('--verbose', action='store_true', help='print every finding instead of the first 12 per kind')
    ap.add_argument('--data', default=DATA_DIR, help='folder with the open-data layers per station (default: tools/station3d_data)')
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
    osm_of = ({keys[0]: json.load(open(args.osm, encoding='utf-8'))} if args.osm
              else fetch_osm({k: STATIONS[k] for k in keys}, args.refresh, args.pbf))
    for key in keys:
        cfg = STATIONS[key]
        b = Builder(key, cfg, osm_of[key], platforms, args.data)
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
            for item in (items if args.verbose else items[:12]):
                log('    ' + item)
            if not args.verbose and len(items) > 12:
                log(f'    ... {len(items) - 12} more (--verbose)')
        log(f'{out}: {size / 1024:.0f} KB' + ('  ** over the 1.5 MB budget **' if size > 1.5e6 else '') + f', {b.seconds:.1f} s')

    index = {}
    for key, cfg in STATIONS.items():
        path = os.path.join(OUT_DIR, f'{key}.js')
        if not os.path.exists(path):
            continue
        m = re.search(r'"uics":(\[[^\]]*\])', open(path, encoding='utf-8').read())
        for uic in (json.loads(m.group(1)) if m else cfg['uics']):
            index[uic] = key
    write_js(os.path.join(OUT_DIR, 'index.js'),
             '// Generated by tools/build_station3d.py: stop id -> station model (stations3d/<key>.js).\n'
             'window.STATION3D_INDEX = ', index)
    log(f'{os.path.join(OUT_DIR, "index.js")}: {len(index)} stop ids')


if __name__ == '__main__':
    main()
