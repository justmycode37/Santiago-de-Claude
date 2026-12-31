// The map of the new look (docs/look-13.md): the iPhone's colours on swisstopo's style, how it lies, the rule for slow frames.
//   node --experimental-test-module-mocks apps/web/tests/test_look_map.mts
import fs from 'node:fs';
import path from 'node:path';
import type { LayerSpecification, StyleSpecification } from 'maplibre-gl';
import { GROUND } from '../src/app/map13-ground.ts';
import { CALM, HOUSES, LEAST, WINDOW, isCovered, pacer } from '../src/app/map13-pace.ts';
import { sign13 } from '../src/app/map13-signs.ts';
import { areaSigns13, isStreet, placeProps13, sportLayers13, sportStrength } from '../src/app/map13-sport.ts';
import { MAP_LAYERS } from '../src/map-layers.ts';
import { standIns } from './page-mocks.mts';
import {
  ROOT,
  anyProxy,
  assert,
  deepEq,
  eq,
  finish,
  group,
  loadMod,
  near,
  test,
  testAsync,
  withGlobals,
  withMocks,
} from './test-util.mts';
const read = (p: string) => fs.readFileSync(path.join(ROOT, p), 'utf8');

group('The ground');
test('has the colours of the iPhone app', () =>
  deepEq(GROUND, JSON.parse(read('apps/ios/Santiago/Resources/Data/Map/ground-colours.json'))));
test('the native overlay template contains no ground paint or raster map', () => {
  const template = JSON.parse(read('shared/map-overlays.json')) as StyleSpecification;
  deepEq(
    template.layers.map((l) => l.id),
    ['transport-query'],
  );
  eq((template.layers[0].paint as Record<string, unknown>)['line-opacity'], 0);
});
test('its stylesheet touches nothing without the switch', () => {
  const css = read('apps/web/styles/map13.css')
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/@keyframes[^{]*\{(?:[^{}]*\{[^}]*\})*\s*\}/g, '')
    .replace(/@media[^{]*\{/g, '');
  for (const [, selector] of css.matchAll(/([^{}]+)\{[^}]*\}/g))
    for (const one of selector.split(/,(?![^(]*\))/)) assert(one.trim().startsWith(':root[data-look]'), one.trim());
});

group('Signs');
test('platforms, places and vehicles render for both themes, unknown signs fall through', () => {
  const labels: string[] = [];
  const ctx = new Proxy(
    {
      measureText: () => ({ width: 20 }),
      fillText: (text: string) => labels.push(text),
    },
    { get: (obj, key) => Reflect.get(obj, key) ?? anyProxy() },
  );
  const document = { createElement: () => ({ getContext: () => ctx }) };
  withGlobals({ document, window: { devicePixelRatio: 2 }, Path2D: class {} }, () => {
    for (const dark of [false, true]) {
      for (const parts of [
        ['s13', 'edge', '3'],
        ['pl', 'train'],
        ['area', 'ski'],
        ['vh', '', '112233', 'ffffff', 'S1'],
      ]) {
        const sign = sign13(parts, dark);
        assert(sign && sign.img.width > 0 && sign.img.height > 0, parts.join());
      }
      eq(sign13(['nothing'], dark), null);
    }
  });
  deepEq(labels, ['3', 'S1', '3', 'S1']);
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
  }[];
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

finish();
