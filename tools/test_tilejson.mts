// Tests for what the <head> fetches ahead of the map (src/tilejson.ts): the first tiles of the view the map opens in,
// as MapLibre asks for them, and the icon sheet and fonts of the style.
//
//   node tools/test_tilejson.mts
import { firstTiles, styleFiles, viewTiles } from '../src/tilejson.ts';
import { swissTileBox } from '../src/map-border.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: string[], b: string[]) => a.length === b.length && a.every((x, i) => x === b[i]);

const T = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
const style = {
  version: 8,
  sprite: 'https://example.ch/sprite/sprite',
  glyphs: 'https://example.ch/fonts/{fontstack}/{range}.pbf',
  sources: {
    base: { type: 'vector', tiles: [T], minzoom: 0, maxzoom: 14 },
    tms: { type: 'vector', tiles: ['https://t/{z}/{x}/{y}'], scheme: 'tms', maxzoom: 14 },
    old: { type: 'vector', url: 'https://example.ch/tiles.json' }, // its tile set not written in: nothing to ask for
    photos: { type: 'raster', tiles: ['https://r/{z}/{x}/{y}'] },
  },
  layers: [
    { id: 'water', type: 'symbol', source: 'base', minzoom: 7, layout: { 'text-font': ['Frutiger Neue Italic'] } },
    { id: 'lake', type: 'symbol', source: 'base', minzoom: 9, layout: { 'text-font': ['match', ['get', 'class'], 'lake_elevation', ['literal', ['Frutiger Neue Italic']], ['literal', ['Frutiger Neue Regular']]] } },
    { id: 'town', type: 'symbol', source: 'base', minzoom: 6, maxzoom: 12, layout: { 'text-font': ['Frutiger Neue Condensed Bold', 'Arial Unicode MS Regular'] } },
    { id: 'poi', type: 'symbol', source: 'base', minzoom: 16, layout: { 'text-font': ['Frutiger Neue Condensed Medium'] } },
    { id: 'road', type: 'line', source: 'base' },
    { id: 'rail', type: 'line', source: 'tms' },
  ],
} as unknown as maplibregl.StyleSpecification;

console.log('First tiles');
// Bern at zoom 13 on a phone (390 × 844): the two tiles MapLibre asks for (recorded in the browser)
const bern = firstTiles(style, [7.4474, 46.948], 13, 390, 844);
check(same(bern.slice(0, 2), [T.replace('{z}/{x}/{y}', '13/4265/2882'), T.replace('{z}/{x}/{y}', '13/4265/2883')]), `Bern at zoom 13: ${bern.slice(0, 2).join(' ')}`);
check(bern.length === 4 && bern[2] === 'https://t/13/4265/5309', `a TMS source counts rows from the south: ${bern[2]}`);
const close = firstTiles(style, [7.4474, 46.948], 15, 390, 844);
check(close.every((u) => u.includes('/14/')), 'past its last zoom the source\'s own tiles of zoom 14 (MapLibre scales them)');
check(firstTiles(style, [7.4474, 46.948], 13.6, 390, 844)[0].includes('/14/'), 'the zoom is rounded, as MapLibre does for vector tiles');

const relief = { ...style, sources: { ...style.sources, relief: { type: 'vector', tiles: ['https://r/{z}/{x}/{y}.pbf'], maxzoom: 14 } },
  layers: [...style.layers, { id: 'scree', type: 'fill', source: 'relief', minzoom: 11 }, { id: 'old', type: 'fill', source: 'tms', maxzoom: 10 }] } as unknown as maplibregl.StyleSpecification;
check(firstTiles(relief, [7.4474, 46.948], 13, 390, 844).some((u) => u.startsWith('https://r/')), 'a source a shown layer draws');
check(!firstTiles(relief, [7.4474, 46.948], 13, 390, 844, (id) => id === 'scree').some((u) => u.startsWith('https://r/')), 'not one whose layers are all hidden (the dark map\'s relief)');
const onlyLow = { ...relief, layers: relief.layers.filter((l) => !('source' in l) || l.source !== 'tms' || l.id === 'old') } as maplibregl.StyleSpecification;
check(!firstTiles(onlyLow, [7.4474, 46.948], 13, 390, 844).some((u) => u.startsWith('https://t/')), 'nor one whose layers are not shown at that zoom');

console.log('Icons and fonts');
const files = styleFiles(style, { from: 13, to: 15, pixelRatio: 2, sprite: true });
check(same(files.slice(0, 2), ['https://example.ch/sprite/sprite@2x.json', 'https://example.ch/sprite/sprite@2x.png']), 'the icon sheet at twice the pixels');
check(same(files.slice(2), ['https://example.ch/fonts/Frutiger Neue Italic/0-255.pbf', 'https://example.ch/fonts/Frutiger Neue Regular/0-255.pbf']),
  `the fonts of the labels at zoom 13–15, also inside expressions: ${files.slice(2).join(' ')}`);
check(styleFiles(style, { from: 6, to: 6, pixelRatio: 1, sprite: true }).includes('https://example.ch/fonts/Frutiger Neue Condensed Bold,Arial Unicode MS Regular/0-255.pbf'),
  'a list of fonts is one request, the fonts joined by commas');
check(styleFiles(style, { from: 13, to: 15, pixelRatio: 1, sprite: false }).every((u) => u.includes('/fonts/')), 'no icon sheet when not asked for');
check(styleFiles(style, { from: 13, to: 15, pixelRatio: 1, sprite: true })[0] === 'https://example.ch/sprite/sprite.json', 'the plain icon sheet at a pixel ratio of 1');

// ---- each base map's first tiles on its own side of the border (src/inline/early.ts) ----
{
  const inBox = (z: number, x: number, y: number) => { const b = swissTileBox(z); return x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3]; };
  const set = { tiles: 'https://o/{z}/{x}/{y}.pbf', maxzoom: 14 };
  const all = (ll: [number, number], zoom = 13) => viewTiles(set, ll, zoom, 390, 844);
  const outside = (ll: [number, number], zoom = 13) => viewTiles(set, ll, zoom, 390, 844, (z, x, y) => !inBox(z, x, y));
  check(all([7.4474, 46.948]).length === 2 && outside([7.4474, 46.948]).length === 0, 'Bern: no tile of the outside base map');
  check(firstTiles(style, [7.4474, 46.948], 13, 390, 844, undefined, inBox).length === bern.length, '… and swisstopo\'s as before');
  check(outside([13.405, 52.52]).length === all([13.405, 52.52]).length && all([13.405, 52.52]).length > 0 && outside([13.405, 52.52])[0].startsWith('https://o/13/'),
    'Berlin: every tile of the outside base map');
  check(firstTiles(style, [13.405, 52.52], 13, 390, 844, undefined, inBox).length === 0 && firstTiles(style, [16.373, 48.208], 13, 390, 844, undefined, inBox).length === 0,
    '… and none of swisstopo\'s, nor in Vienna');
  check(outside([9.99, 53.55], 16.4)[0].startsWith('https://o/14/'), 'a set\'s tiles go no further in than its last zoom');
  check(outside([8.2, 46.8], 5).length > 0 && firstTiles(style, [8.2, 46.8], 5, 390, 844, undefined, inBox).length > 0, 'the whole country at once: tiles of both');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
