// The map of the new look (docs/look-13.md): the iPhone's colours on swisstopo's style, how it lies, the rule for slow frames, the trees.
//   node apps/web/tests/test_look_map.mts
import fs from 'node:fs';
import path from 'node:path';
import type { LayerSpecification, StyleSpecification } from 'maplibre-gl';
import { toEcef } from '../src/building-tiles.ts';
import { GROUND, groundStyle } from '../src/app/map13-ground.ts';
import { CALM, HOUSES, Kept, LEAST, WINDOW, isCovered, pacer } from '../src/app/map13-pace.ts';
import { routeLook } from '../src/app/map13-route.ts';
import { TONES, sign13 } from '../src/app/map13-signs.ts';
import { areaSigns13, isStreet, placeProps13, sportLayers13, sportStrength } from '../src/app/map13-sport.ts';
import { MAP_LAYERS } from '../src/map-layers.ts';
import { markable, twins } from '../src/app/map13-twins.ts';
import { USUAL, asideOf, chosenFrom, pitchAt, roomFor } from '../src/app/map13-tilt.ts';
import {
  BUSH,
  FINE,
  FIR,
  FORMS,
  STRIDE,
  fineAt,
  fitTrees,
  plot,
  plotsAround,
  readTrees,
  seenAt,
  standTrees,
  treeMesh,
} from '../src/app/map13-tree-file.ts';
import { ROOT, assert, deepEq, eq, finish, group, near, test } from './test-util.mts';
const read = (p: string) => fs.readFileSync(path.join(ROOT, p), 'utf8');

group('The ground');
test('has the colours of the iPhone app', () =>
  deepEq(GROUND, JSON.parse(read('apps/ios/Santiago/Resources/Data/Map/ground-colours.json'))));
const layer = (id: string, type: string, source: string, paint: object, more: object = {}) =>
  ({ id, type, source: 's', 'source-layer': source, paint, ...more }) as unknown as LayerSpecification;
const BASE = {
  version: 8,
  sources: { s: { type: 'vector', tiles: ['x'] } },
  layers: [
    { id: 'background', type: 'background', paint: { 'background-color': '#abcdef' } },
    layer(
      'public_transport',
      'line',
      'transportation',
      { 'line-color': '#ff0000' },
      { filter: ['all', ['in', 'class', 'rail', 'transit']] },
    ),
    layer('building', 'fill', 'building', { 'fill-color': '#c0a0ff' }),
    layer('something_new', 'fill', 'x', { 'fill-color': '#ff0000' }),
  ],
} as StyleSpecification;
test('leaves no colour of its own: no red railways, no lilac houses, and what is new keeps only its light', () => {
  for (const dark of [false, true]) {
    const layers = groundStyle(BASE, dark).layers,
      of = (id: string) => layers.find((l) => l.id === id)!.paint as Record<string, unknown>;
    eq(of('background')['background-color'], dark ? GROUND.ground[1] : '#f1f1f1', 'light: the colour, a little sunlit');
    assert(
      JSON.stringify(of('building')).includes(dark ? GROUND.house[1] : '#e3e3e3') &&
        !/ff0000|c0a0ff/.test(JSON.stringify(layers)),
      JSON.stringify(layers),
    );
  }
});
test('tracks are beds with rails near by; a filter of the old form stays one (the two forms may not be mixed)', () => {
  const layers = groundStyle(BASE, false).layers,
    bed = layers.find((l) => l.id === 'public_transport-bed') as { filter?: unknown[] };
  deepEq(bed.filter, ['all', ['in', 'class', 'rail', 'transit'], ['==', 'class', 'rail']]);
  assert(['-rails', '-gap', '-other'].every((e) => layers.some((l) => l.id === 'public_transport' + e)));
});
test("rock, tunnels and borders are as quiet as in the iPhone's world", () => {
  const swift = read('apps/ios/Santiago/World/Model/GroundStyle.swift'),
    more = [
      layer('hachure', 'fill', 'hachure', { 'fill-color': '#ff0000', 'fill-opacity': 1 }),
      layer('tunnel_road', 'line', 'x', { 'line-color': '#ff0000' }),
    ];
  assert(
    swift.includes('[(10, 0), (12, 0.1), (15, 0.2)] : [(10, 0.05), (12, 0.15), (14, 0.25)]') &&
      swift.includes('[(11, 0.7), (13, 0.5), (15, 0.3), (16.5, 0.2)]'),
    'the iPhone has other numbers now',
  );
  for (const dark of [false, true]) {
    const [rock, tunnel] = ['hachure', 'tunnel_road'].map(
      (id) =>
        groundStyle({ ...BASE, layers: [...BASE.layers, ...more] }, dark).layers.find((l) => l.id === id)!
          .paint as Record<string, unknown[]>,
    );
    deepEq(rock['fill-opacity'].slice(3, 9), dark ? [10, 0, 12, 0.1, 15, 0.2] : [10, 0.05, 12, 0.15, 14, 0.25]);
    deepEq(tunnel['line-opacity'].slice(3), [11, 0.7, 13, 0.5, 15, 0.3, 16.5, 0.2]);
  }
});
test("the shade at the houses' feet lies under them and has one opacity for all of its lines", () => {
  const layers = groundStyle(BASE, false).layers,
    at = layers.findIndex((l) => l.id === 'building_shadow'),
    paint = layers[at].paint as Record<string, unknown>;
  assert(at >= 0 && layers[at + 1].id === 'building' && 'line-layer-opacity' in paint && !('line-opacity' in paint));
});
test('the style that was fetched is left as it is', () => {
  const before = JSON.stringify(BASE);
  groundStyle(BASE, true);
  eq(JSON.stringify(BASE), before);
});
test('MapLibre still has the insides the look leans on (evenShade and ownNames in map13.ts)', () => {
  const dist = path.join(ROOT, 'node_modules/maplibre-gl/dist'),
    js = fs
      .readdirSync(dist)
      .filter((f) => /\.mjs$/.test(f) && !f.includes('dev'))
      .map((f) => fs.readFileSync(path.join(dist, f), 'utf8'))
      .join('\n');
  for (const name of [
    'renderLayer(',
    'layerComposite',
    'line-layer-opacity',
    'blendEquation',
    'currentPass',
    '_getAndCacheGlyphsPromise',
    '_drawGlyph',
  ])
    assert(js.includes(name), name);
});
test('its stylesheet touches nothing without the switch', () => {
  const css = read('apps/web/styles/map13.css')
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/@keyframes[^{]*\{(?:[^{}]*\{[^}]*\})*\s*\}/g, '')
    .replace(/@media[^{]*\{/g, '');
  for (const [, selector] of css.matchAll(/([^{}]+)\{[^}]*\}/g))
    for (const one of selector.split(/,(?![^(]*\))/)) assert(one.trim().startsWith(':root[data-look]'), one.trim());
});

group('A journey on the map');
const way = (id: string, paint = {}) =>
  ({
    id,
    type: 'line',
    source: 'route',
    paint: { 'line-opacity': 0.7, ...paint },
    filter: ['==', ['get', 'kind'], 'walk'],
  }) as unknown as LayerSpecification;
test('a walk is dots of one grey, a ride keeps its colour; every layer keeps its id, place and strength', () => {
  for (const dark of [false, true]) {
    const layers = [
      'route-ride-casing',
      'route-ride-casing-under',
      'route-ride-tunnel',
      'route-ride',
      'route-depth-1',
      'route-walk-casing',
      'route-walk',
      'route-walk-tunnel',
      'route-walk-arrows',
      'route-stops',
    ].map((id) => way(id, id === 'route-ride' ? { 'line-color': '#123456' } : {}));
    const ids = layers.map((l) => l.id),
      by = (id: string) =>
        layers.find((l) => l.id === id) as LayerSpecification & {
          paint: Record<string, unknown>;
          layout?: Record<string, unknown>;
          filter: unknown;
        };
    routeLook(layers, dark);
    deepEq(
      layers.map((l) => l.id),
      ids,
    );
    for (const id of ['route-walk', 'route-walk-tunnel'])
      deepEq(
        [by(id).paint['line-color'], by(id).paint['line-dasharray'], by(id).paint['line-opacity']],
        [TONES[dark ? 'dark' : 'light'].ink, [0.01, 1.75], 0.7],
      );
    eq(by('route-ride').paint['line-color'], '#123456');
    deepEq(by('route-ride-tunnel'), way('route-ride-tunnel'), 'a tunnel is as journey-map.ts draws it, in both looks');
    eq(by('route-walk-arrows').minzoom, 15.5);
    deepEq(by('route-walk-casing').filter, by('route-depth-1').filter, 'neither is drawn');
    assert(JSON.stringify(by('route-walk').filter) !== JSON.stringify(by('route-depth-1').filter));
  }
});
test("the widths are JourneyMapLayer.swift's, there and here", () => {
  const swift = read('apps/ios/Santiago/Map/Layers/JourneyMapLayer.swift'),
    own = read('apps/web/src/app/journey-map.ts');
  for (const [name, a, b] of [
    ['edge', 9, 10.5],
    ['ride', 6.5, 8],
    ['walk', 3.5, 6],
  ] as const)
    assert(swift.includes(`[(10, ${a}), (17, ${b})]`) && own.includes(`${name}: [${a}, ${b}]`), name);
});
test('its signs are drawn anew under their old names, all others by the app as before', () => {
  for (const k of ['sg', 'lv', 'arr', 'portal', 'pin'])
    assert(
      new RegExp(`^  ${k}: \\(`, 'm').test(read('apps/web/src/app/overlays.ts')) &&
        new RegExp(`case '${k}'`).test(read('apps/web/src/app/map13-signs.ts')),
      k,
    );
  eq(sign13(['nothing', 'light'], false), null);
});

group('How the map lies');
test('flat over the country, across the land near by, and back to what was chosen', () => {
  deepEq([pitchAt(8), pitchAt(11.5), pitchAt(14), pitchAt(18)], [0, 0, USUAL, USUAL]);
  near(chosenFrom(pitchAt(13, 55), 13)!, 55, 1e-9);
  deepEq([chosenFrom(3, 16), chosenFrom(30, 11.6)], [null, USUAL]);
});
test('what fits a flat map is a little further off on a tilted one', () => {
  eq(roomFor(100, 100, 0, 800), 0);
  assert(roomFor(100, 200, 45, 800) < 0);
});
test('the free part beside the column stays free from further off', () => {
  const c = asideOf([7.4, 46.9], [7.3, 46.9], 2),
    same = asideOf([7.4, 46.9], [7.3, 47], 1);
  near(c[0], 7.2, 1e-9);
  near(c[1], 46.9, 1e-9);
  near(same[0], 7.3, 1e-9);
  near(same[1], 47, 1e-9);
});

group('Slow frames');
const run = (p: ReturnType<typeof pacer>, ms: number, n: number) =>
  Array.from({ length: n }, () => p.frame(ms)).filter(Boolean).length;
test('a few slow frames change nothing, many of them one level each time, at most to the last', () => {
  const p = pacer();
  for (let i = 0; i < 300; i++) p.frame(i % 5 ? 16.7 : 40);
  eq(p.level(), 0);
  run(p, 40, WINDOW);
  eq(p.level(), 1);
  run(p, 40, WINDOW * 10);
  eq(p.level(), LEAST);
});
test('a long calm stretch brings one level back, once a visit; a pause is no slow frame', () => {
  const p = pacer();
  eq(run(p, 900, 500), 0);
  run(p, 40, WINDOW * 2);
  eq(p.level(), 2);
  run(p, 16.7, CALM);
  eq(p.level(), 1);
  run(p, 16.7, CALM * 3);
  eq(p.level(), 1);
});
test('a phone that saves power has 30 pictures a second and is not slow; one that misses every other of those is', () => {
  const p = pacer();
  for (let i = 0; i < WINDOW * 4; i++) p.frame(33.4, 33.3);
  eq(p.level(), 0);
  for (let i = 0; i < WINDOW * 2; i++) p.frame(i % 2 ? 66.7 : 33.3, 33.3);
  assert(p.level() > 0);
  const slow = pacer();
  run(slow, 33.4, WINDOW);
  eq(slow.level(), 1, 'on a screen that could do 60');
});
test('"no roof here" is kept for a second while tiles are missing, else for good', () => {
  const k = new Kept();
  eq(k.get('a', 0), undefined);
  deepEq([k.set('a', false, false, 0), k.get('a', 999), k.get('a', 1000)], [false, false, undefined]);
  k.set('a', true, true, 1000);
  eq(k.get('a', 1e9), true);
});
test('fewer houses with each level, all of them without the switch', () => {
  eq(HOUSES[0], 1);
  eq(HOUSES.length, LEAST + 1);
  assert(HOUSES.every((v, i) => !i || v < HOUSES[i - 1]));
});

test('behind Now and Explore the map is not drawn on, unless it is seen: beside them on a desktop, or while something needs it', () => {
  deepEq(
    [
      { page: 'now', size: 'phone' },
      { page: 'explore', size: 'between' },
      { page: 'explore', size: 'desktop' },
    ].map(isCovered),
    [true, true, true],
  );
  deepEq(
    [
      { page: 'map', size: 'phone' },
      { page: 'now', size: 'phone', busy: '' },
      { page: 'now', size: 'desktop' },
      { page: 'explore', size: 'desktop', busy: '' },
      {},
    ].map(isCovered),
    [false, false, false, false, false],
  );
  const loop = /function loopFrame[\s\S]*?\n}/.exec(read('apps/web/src/app/live-vehicles.ts'))![0];
  assert(
    loop.indexOf('isCovered(') > 0 && loop.indexOf('isCovered(') < loop.indexOf('driveOn('),
    'the vehicles ask first',
  );
});
group('Trees');
const BERN: LngLat = [7.4391, 46.949];
function i3dm(trees: [lng: number, lat: number, ground: number, tall: number][]): Uint8Array {
  const pad = (s: string) => new TextEncoder().encode(s.padEnd(Math.ceil(s.length / 8) * 8)),
    n = trees.length,
    rtc = toEcef(...BERN, 600);
  const ft = pad(
      JSON.stringify({
        INSTANCES_LENGTH: n,
        RTC_CENTER: rtc,
        POSITION: { byteOffset: 0 },
        SCALE: { byteOffset: n * 12 },
      }),
    ),
    bt = pad(JSON.stringify({ Height: trees.map((t) => t[2]) }));
  const out = new Uint8Array(32 + ft.length + n * 16 + bt.length),
    v = new DataView(out.buffer);
  out.set(new TextEncoder().encode('i3dm'));
  [1, out.length, ft.length, n * 16, bt.length].forEach((x, i) => v.setUint32(4 + i * 4, x, true));
  out.set(ft, 32);
  trees.forEach(([lng, lat, h, tall], i) => {
    toEcef(lng, lat, h + 50).forEach((c, k) => v.setFloat32(32 + ft.length + i * 12 + k * 4, c - rtc[k], true));
    v.setFloat32(32 + ft.length + n * 12 + i * 4, tall, true);
  });
  out.set(bt, 32 + ft.length + n * 16);
  return out;
}
const cmpt = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(16 + parts.reduce((s, p) => s + p.length, 0)),
    v = new DataView(out.buffer);
  out.set(new TextEncoder().encode('cmpt'));
  [1, out.length, parts.length].forEach((x, i) => v.setUint32(4 + i * 4, x, true));
  let at = 16;
  for (const p of parts) out.set(p, at), (at += p.length);
  return out;
};
test("swisstopo's tiles: the one a place is in comes first, all lie within reach, none outside Switzerland", () => {
  const all = plotsAround(BERN, 500),
    [first] = all;
  assert(
    first.west <= BERN[0] &&
      first.east >= BERN[0] &&
      first.south <= BERN[1] &&
      first.north >= BERN[1] &&
      all.length > 4 &&
      all.length < 40,
    `${all.length}`,
  );
  eq(plot(first.x, first.y).url, `https://3d.geo.admin.ch/ch.swisstopo.vegetation.3d/v1/20250728/10/${first.key}.i3dm`);
  eq(plotsAround([2.35, 48.85], 500).length, 0);
});
test('a tile is read: place, ground and height, also from parts put together', () => {
  const one = i3dm([
      [7.4391, 46.949, 540, 12],
      [7.4401, 46.9495, 541, 20],
      [7.44, 46.949, 540, 0.5],
    ]),
    t = readTrees(one.buffer as ArrayBuffer, BERN);
  eq(t.length, 8); // (the third is no tree)
  near(t[0], 0, 0.3);
  near(t[1], 0, 0.3);
  near(t[4], 76, 0.6);
  near(t[5], 55.7, 0.6);
  deepEq([t[2], t[3], t[6], t[7]], [540, 12, 541, 20]);
  eq(readTrees(cmpt(one, one).buffer as ArrayBuffer, BERN).length, 16);
  let failed = false;
  try {
    readTrees(new Uint8Array(64).buffer, BERN);
  } catch {
    failed = true;
  }
  assert(failed);
});
const many = (n: number, tall: number, sea: number) =>
  new Float32Array(Array.from({ length: n }, (_, i) => [i % 30, i / 30, sea, tall]).flat());
test('they stand on the drawn land, the same ones each time, those seen from furthest away first', () => {
  const a = standTrees(many(400, 15, 540), 7, (x) => 500 + x * 0.1),
    b = standTrees(many(400, 15, 540), 7, (x) => 500 + x * 0.1),
    bytes = new Uint8Array(a.data);
  deepEq(new Uint8Array(b.data), bytes);
  eq(a.count * STRIDE, a.data.byteLength);
  assert(a.low > 498 && a.high < 519, `${a.low} ${a.high}`);
  for (let i = 1; i < a.count; i++) assert(bytes[i * STRIDE + 16] <= bytes[(i - 1) * STRIDE + 16]);
});
test('bushes are bushes, higher up the firs are more, and none hangs in a wall of rock', () => {
  const share = (tall: number, sea: number, of: (f: number) => boolean) =>
    ((s) =>
      Array.from({ length: s.count }, (_, i) => new Uint8Array(s.data)[i * STRIDE + 14]).filter(of).length / s.count)(
      standTrees(many(600, tall, sea), 1),
    );
  eq(
    share(2, 500, (f) => f >= BUSH),
    1,
  );
  const fir = (f: number) => f >= FIR && f < BUSH;
  assert(share(15, 500, fir) < 0.2 && share(15, 1500, fir) > 0.8);
  eq(standTrees(many(50, 15, 900), 1, (x) => 500 + x * 2.5).count, 0);
});
test('every form has the same triangles, and its points lie within the tree', () => {
  for (const fine of FINE) {
    const m = treeMesh(fine);
    eq(m.points.length, FORMS * m.each * 8);
    assert(Math.max(...m.triangles) === m.each - 1);
    for (let i = 0; i < m.points.length; i += 8)
      assert(
        Math.hypot(m.points[i], m.points[i + 1]) < 1.3 && m.points[i + 2] > -0.15 && m.points[i + 2] <= 1.05,
        `${m.points.slice(i, i + 3)}`,
      );
  }
});
test('never more triangles than there may be: first coarser, then less far', () => {
  const tiles = Array.from({ length: 60 }, (_, i) => ({ count: 900, away: 100 + i * 20 })),
    cost = [110, 60, 10];
  for (const most of [200_000, 90_000, 40_000]) {
    const f = fitTrees(tiles, cost, 1200, most),
      all = tiles.reduce((s, t) => s + seenAt(t.count, t.away, f.reach) * cost[fineAt(t.away, f.fine)], 0);
    assert(all <= most, `${all} of ${most}`);
  }
  deepEq(fitTrees(tiles.slice(0, 1), cost, 1200, 200_000), { fine: 1.4, reach: 1200 });
  eq(seenAt(100, 1300, 1200), 0);
});
group('the ski and bike add-ons');
test('their places are the small signs of all places, the one bike shop before the many cafés, and no coloured dots', () => {
  const [places, ...rest] = sportLayers13(
    'mtb',
    [
      { id: 'mtb-places', type: 'circle', source: 'mtb' },
      { id: 'mtb-place-names', type: 'symbol', source: 'mtb' },
    ],
    false,
  ) as { type: string; minzoom: number; layout: Record<string, unknown> }[];
  deepEq(
    [
      places.type,
      places.minzoom,
      rest.map((l) => (l as unknown as { id: string }).id),
      places.layout['icon-allow-overlap'],
    ],
    ['symbol', 13.2, ['mtb-area-signs'], undefined],
  );
  for (const k of [
    'restaurant',
    'cafe',
    'bar',
    'pub',
    'fast_food',
    'alpine_hut',
    'bicycle',
    'bicycle_rental',
    'bicycle_repair_station',
    'kiosk',
  ])
    assert(MAP_LAYERS.GLYPHS[placeProps13(k).gl], k);
  assert(
    placeProps13('bicycle').o < placeProps13('restaurant').o &&
      placeProps13('restaurant').o < placeProps13('cafe').o &&
      placeProps13('cafe').o < placeProps13('bar').o,
  );
});
test('a street is no trail, unless it has a grade or a name that says so', () => {
  deepEq(
    [
      { k: 'residential', n: 'Seestrasse' },
      { k: 'track' },
      { k: 'path' },
      { k: 'track', d: 1 },
      { k: 'cycleway', n: 'Flowtrail Weissenstein' },
    ].map(isStreet),
    [true, true, false, false, false],
  );
});
test('they step back while a journey lies over them, unless their own sheet is open', () => {
  const of = (...a: Parameters<typeof sportStrength>) =>
    Object.fromEntries(sportStrength(...a).map(([l, p, v]) => [l + ' ' + p, v]));
  deepEq(
    [of('mtb', 'nothing', false), of('mtb', 'journey', false), of('mtb', 'journey', true), of('mtb', 'way', true)].map(
      (o) => [
        o['mtb-trails line-opacity'],
        (o['mtb-places icon-opacity'] as unknown[]).at(-1),
        o['mtb-places text-opacity'],
        o['mtb-line-names text-opacity'],
      ],
    ),
    [
      [1, 1, 1, 1],
      [0.35, 0.45, 0, 0],
      [1, 1, 1, 1],
      [0.25, 0.45, 0.45, 0],
    ],
  );
});
test('from afar an area is one sign: the largest first, none nearer than 58 points to another', () => {
  const areas = JSON.parse(read('data/ski/areas.json')) as {
      id: string;
      n: string;
      b: [number, number, number, number];
    }[],
    swift = read('apps/ios/Santiago/Outdoors/Model/SportMapParts.swift');
  assert(swift.includes('gap: Double = 58'), 'the iPhone has another gap now');
  const far = areaSigns13(areas, 8.5),
    near2 = areaSigns13(areas, 12),
    px = (512 * 2 ** 8.5) / 360;
  assert(
    far.length > 10 && far.length < near2.length && near2.length <= areas.length,
    `${far.length}, ${near2.length} of ${areas.length}`,
  );
  for (const [i, a] of far.entries())
    for (const b of far.slice(i + 1))
      assert(
        Math.hypot((a.at[0] - b.at[0]) * px, ((a.at[1] - b.at[1]) * px) / Math.cos((46.8 * Math.PI) / 180)) > 56,
        `${a.area.id}, ${b.area.id}`,
      );
  eq(areaSigns13(areas, 9.4).length, areaSigns13(areas, 9.1).length, 'in steps of half a zoom');
  deepEq([areaSigns13([], 9), areaSigns13(areas.slice(0, 1), 9).map((s) => s.area.id)], [[], [areas[0].id]]);
  const signs = (over: 'nothing' | 'journey' | 'way') =>
    sportStrength('ski', over, false)
      .filter(([l]) => l === 'ski-area-signs')
      .map(([, , v]) => v);
  deepEq(
    [signs('nothing'), signs('journey'), signs('way')],
    [
      [1, 1],
      [0.45, 0],
      [0, 0],
    ],
  );
});

group('One name for a stop');
test('of like-named points near each other one keeps its name, whatever order they come in; far apart both do', () => {
  const all = [
    { id: 'b', name: 'Bern', at: [7.4397, 46.9497] },
    { id: 'a', name: 'Bern', at: [7.4382, 46.9492] },
    { id: 'c', name: 'Dorf', at: [7.44, 46.95] },
    { id: 'd', name: 'Dorf', at: [7.6, 46.9] },
  ] as Parameters<typeof twins>[0];
  deepEq([twins(all), twins([...all].reverse()), twins([all[0], all[0]])], [['b'], ['b'], []]);
});
test('the style knows the stops by their number', () => {
  const style = {
    version: 8,
    sources: { base: { type: 'vector' } },
    layers: [
      { id: 'stations', type: 'symbol', source: 'base', 'source-layer': 'poi' },
      { id: 'stops_near', type: 'symbol', source: 'base', 'source-layer': 'poi' },
    ],
  } as StyleSpecification;
  markable(style);
  deepEq(
    [
      (style.sources.base as { promoteId?: unknown }).promoteId,
      style.layers.map((l) => Object.keys(l.paint ?? {}).join()),
    ],
    [{ poi: 'feature_id' }, ['text-opacity,icon-opacity', 'text-opacity']],
  );
});
finish();
