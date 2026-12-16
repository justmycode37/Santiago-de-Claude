// Tests for map borders, outside style/dark/MVT clipping, tile fetching, and map region bounds.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { allInside, sideAt, sidesIn, swissTileBox, tileSide } from '../src/map-border.ts';
import { inRings, tileRings, withoutInside } from '../src/vector-lines.ts';
import { OUTSIDE_ADDRESS_WAIT_MS, OUTSIDE_RETRY_MS, baseRequests, inSwissData, outsideTiles, partsOutside } from '../src/map-tiles.ts';
import { OUTSIDE, OUTSIDE_SCHEME, OUTSIDE_SOURCE, SWISS_GROUND, outsideStopLayers, swissSource, withOutside } from '../src/map-outside.ts';
import { OUTSIDE_PREFIX, hiddenInDark, makeDarkStyle, swissId } from '../src/map-style.ts';
import { coverageBounds, inCoverage, mapLimits, metaRegions, onRegions, regions, swissOnly } from '../src/regions.ts';
import { cleanLocation } from '../src/map-start.ts';
import { tileOf } from '../src/geo.ts';
import { checkDeep, checkEq, checkFn, checkFnN, mkReg, mvtField as field, mvtGeom as geom, mvtStr as str, mvtVarint as varint } from './dach-test-helpers.mts';

// ---- map border, zooms, allInside, sidesIn, baseRequests, outsideTiles ----
const IN: Record<string, [number, number]> = { Bern: [7.4474, 46.948], 'Zürich HB': [8.5402, 47.3782], Luzern: [8.31, 47.05], Vaduz: [9.521, 47.141], Lausanne: [6.63, 46.52], Chur: [9.53, 46.85], Bellinzona: [9.02, 46.19], Sion: [7.36, 46.23], Winterthur: [8.72, 47.5] };
const OUT: Record<string, [number, number]> = { Berlin: [13.405, 52.52], Wien: [16.373, 48.208], 'München': [11.575, 48.137], Hamburg: [9.993, 53.551], Innsbruck: [11.4, 47.26], 'Freiburg im Breisgau': [7.85, 47.995], Stuttgart: [9.18, 48.78], Milano: [9.19, 45.46], Lyon: [4.83, 45.76], Friedrichshafen: [9.48, 47.65], Dornbirn: [9.74, 47.41], Como: [9.085, 45.81], Annecy: [6.13, 45.9], Singen: [8.84, 47.76] };
const EDGE: Record<string, [number, number]> = { 'Kreuzlingen/Konstanz': [9.173, 47.657], 'Basel Badischer Bahnhof': [7.607, 47.567], Chiasso: [9.03, 45.832], 'Büsingen (German enclave)': [8.69, 47.697], "Campione d'Italia (Italian enclave)": [8.971, 45.968], 'St. Margrethen': [9.63, 47.452], 'Le Locle–Col-des-Roches': [6.72, 47.05] };
const PARIS: [number, number] = [2.35, 48.86];

for (const [side, pts] of [['in', IN], ['out', OUT], ['edge', EDGE]] as const) for (const [name, ll] of Object.entries(pts)) assert.strictEqual(sideAt(ll), side, `${name} is ${side}`);
const [bx, by] = tileOf(IN.Bern, 14), [kx, ky] = tileOf(EDGE['Kreuzlingen/Konstanz'], 14), [ox, oy] = tileOf(OUT.Berlin, 14), [mx, my] = tileOf(OUT['München'], 14);
const [x0, y0, x1, y1] = swissTileBox(12);
checkFnN(tileSide, [
  [[15, bx * 2 + 1, by * 2], 'in'], [[18, bx * 16 + 5, by * 16 + 9], 'in'], [[13, bx >> 1, by >> 1], 'in'], [[11, bx >> 3, by >> 3], 'in'],
  [[6, 33, 22], 'edge'], [[3, 4, 2], 'edge'], [[0, 0, 0], 'edge'], [[12, kx >> 2, ky >> 2], 'edge'], [[10, kx >> 4, ky >> 4], 'edge'],
  [[6, 34, 21], 'out'], [[8, 137, 83], 'out'], [[10, 550, 335], 'out'], [[12, x0 - 1, y0], 'out'], [[12, x1 + 1, y1], 'out'], [[14, 0, 0], 'out'],
], 'tileSide');
{
  let wrong = 0;
  const sides = { in: 0, out: 0, edge: 0 };
  for (let x = x0 - 1; x <= x1 + 1; x++) for (let y = y0 - 1; y <= y1 + 1; y++) {
    const kids = new Set<string>();
    for (let i = 0; i < 4; i++) for (let j = 0; j < 4; j++) kids.add(tileSide(14, x * 4 + i, y * 4 + j));
    const got = tileSide(12, x, y);
    sides[got]++;
    if (got !== (kids.size > 1 ? 'edge' : [...kids][0])) wrong++;
  }
  checkEq([[wrong, 0, 'z12 matches 16 z14 children'], [sides.in > 600 && sides.edge > 150 && sides.out > 100, true, 'z12 side counts']]);
}

// ---- tileRings, inRings, malformed MVT bytes, inSwissData ----
{
  const sq = (a: number, b: number): [number, number][] => [[a, a], [b, a], [b, b], [a, b]], hole = sq(1000, 2000).reverse();
  const fPoly = (v: number, g: number[]) => field(2, [...field(2, [0, v]), 0x18, 3, ...field(4, g)]);
  const otherLayer = field(3, [...field(1, str('water')), ...fPoly(0, geom(sq(0, 10), true)), ...field(3, str('iso_a2')), ...field(4, field(1, str('CH')))]);
  const adminLayer = field(3, [...field(1, str('administrative_unit')), ...fPoly(0, [...geom(sq(-128, 3000), true), ...geom(hole, true, [-128, 3000])]), ...fPoly(1, geom(sq(3500, 4000), true)), ...field(3, str('iso_a2')), ...field(4, field(1, str('CH'))), ...field(4, field(1, str('DE'))), 0x28, ...varint(4096)]);
  const made = tileRings(new Uint8Array([...otherLayer, ...adminLayer]), 'administrative_unit', 'iso_a2', new Set(['CH', 'LI']));
  checkFnN((x: number, y: number) => inRings(made.rings, x, y), [[[500, 500], true], [[-50, 10], true], [[1500, 1500], false], [[3700, 3700], false], [[3200, 100], false]], 'inRings');
  checkFn(inSwissData, [[IN.Bern, true], [IN.Vaduz, true], [OUT.Berlin, false], [OUT.Wien, false], [EDGE['Kreuzlingen/Konstanz'], null]], 'inSwissData');
  checkEq([
    [made.extent, 4096, 'extent'], [made.rings.length, 2, 'outer + hole'], [made.rings[0].length, 8, '8 coords'], [made.rings[0][0], -128, 'buffer coord'], [made.rings[1][0], hole[0][0], 'hole start'],
    [tileRings(new Uint8Array(0), 'administrative_unit', 'iso_a2', new Set(['CH'])).rings.length, 0, 'empty tile'],
    [tileRings(new Uint8Array([0x1a, 0x09, 0x0a, 0x01, 0x78, 0x12, 0x04, 0x12, 0x01, 0x00, 0x03]), 'x', 'k', new Set(['v'])).rings.length, 0, 'malformed tags'],
  ]);
}

// ---- partsOutside line clipping ----
const half = [[-128, -128, 2048, -128, 2048, 4224, -128, 4224]];
{
  const parts = (pts: [number, number][]) => partsOutside(pts, half, 4096, 0, 0, 0), near = (a: number, b: number) => Math.abs(a - b) < 0.01;
  const out = parts([[-30, 10], [-10, 10], [10, 10], [30, 10]]), back = parts([[30, 10], [10, 10], [-10, 10], [-30, 20], [-10, 30], [10, 30], [40, 30]]);
  assert.deepStrictEqual(parts([[5, 10], [20, 10], [50, 12]]), [[[5, 10], [20, 10], [50, 12]]], 'wholly outside kept');
  checkEq([
    [parts([[-50, 10], [-20, 10], [-5, 12]]).length, 0, 'wholly inside'], [out.length, 1, 'exiting 1 part'], [out[0].length, 3, 'exiting 3 verts'],
    [near(out[0][0][0], 0) && near(out[0][0][1], 10), true, 'exiting starts on border'], [out[0][2][0], 30, 'exiting keeps endpoint'],
    [back.length, 2, 're-exiting 2 parts'], [back[0].length, 3, 'part 1 verts'], [near(back[0].at(-1)![0], 0), true, 'part 1 ends on border'],
    [back[1].length, 3, 'part 2 verts'], [near(back[1][0][0], 0) && near(back[1][0][1], 30), true, 'part 2 starts on border'],
    [parts([[10, 10]]).length, 0, 'single point'], [parts([]).length, 0, 'empty line'],
  ]);
}

// ---- allInside & sidesIn views ----
{
  const box = (ll: [number, number], km: number, z: number) => allInside(ll[0] - km / 75, ll[1] - km / 111, ll[0] + km / 75, ll[1] + km / 111, z);
  const view = (ll: [number, number], km: number) => { const h = sidesIn(ll[0] - km / 75, ll[1] - km / 111, ll[0] + km / 75, ll[1] + km / 111); return (h.inside ? 'swiss' : '') + (h.beyond ? '+outside' : ''); };
  checkFnN(box, [
    [[IN.Bern, 4, 14], true], [[IN['Zürich HB'], 4, 14.7], true], [[IN.Luzern, 4, 16], true], [[IN.Sion, 3, 15], true], [[IN.Bern, 20, 11], true],
    [[IN.Bern, 120, 8], false], [[EDGE['Kreuzlingen/Konstanz'], 2, 15], false], [[EDGE['Basel Badischer Bahnhof'], 2, 15], false],
    [[[6.143, 46.205], 4, 14], false], [[OUT.Berlin, 2, 15], false], [[OUT.Innsbruck, 2, 15], false], [[IN['Zürich HB'], 30, 10], false], [[IN['Zürich HB'], 8, 12], true],
  ], 'allInside');
  checkFnN(view, [
    [[IN.Bern, 2], 'swiss'], [[IN['Zürich HB'], 2], 'swiss'], [[IN.Luzern, 2], 'swiss'], [[IN.Sion, 2], 'swiss'], [[IN.Bern, 30], 'swiss'], [[IN.Luzern, 40], 'swiss'],
    [[OUT.Berlin, 2], '+outside'], [[OUT.Innsbruck, 2], '+outside'], [[OUT.Berlin, 40], '+outside'], [[EDGE['Kreuzlingen/Konstanz'], 2], 'swiss+outside'],
    [[EDGE['Basel Badischer Bahnhof'], 2], 'swiss+outside'], [[IN.Bern, 150], 'swiss+outside'], [[OUT.Berlin, 700], 'swiss+outside'],
  ], 'sidesIn');
  for (const [name, ll] of Object.entries(IN)) assert.strictEqual(box(ll, 0.75, 15), view(ll, 0.75) === 'swiss', `${name}: allInside matches sidesIn`);
  checkEq([[allInside(-170, -80, 170, 80, 14), false, 'world box'], [allInside(8, 47, 7, 46, 14), false, 'inverted box']]);
  checkDeep([[sidesIn(-170, -80, 170, 80), { inside: true, beyond: true }, 'world'], [sidesIn(8, 47, 7, 46), { inside: true, beyond: true }, 'inverted'], [sidesIn(-30, 40, -20, 45), { inside: false, beyond: true }, 'Atlantic']]);
}

// ---- baseRequests & outsideTiles ----
const V = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0', R = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.relief.vt/v1.0.0', PH = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857';
{
  let more = true;
  const ask = baseRequests(() => more);
  checkFnN(ask, [
    [[`${V}/14/${bx}/${by}.pbf`, 'Tile'], undefined], [[`${R}/13/${bx >> 1}/${by >> 1}.pbf`, 'Tile'], undefined], [[`${PH}/16/${bx * 4}/${by * 4}.jpeg`, 'Tile'], undefined],
    [[`${PH}/14/${kx}/${ky}.jpeg`, 'Tile'], undefined], [[`${V}/14/${kx}/${ky}.pbf`, 'Source'], undefined], [['https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Regular/0-255.pbf', 'Glyphs'], undefined],
    [['https://tiles.mapterhorn.com/14/8802/5373.webp', 'Tile'], undefined], [[`https://tiles.openfreemap.org/planet/x/14/${ox}/${oy}.pbf`, 'Tile'], undefined],
  ], 'baseRequests untouched');
  checkEq([
    [ask(`${V}/14/${kx}/${ky}.pbf`, 'Tile')?.url, `swissbase://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/${kx}/${ky}.pbf`, 'border base rewritten'],
    [ask(`${V}/14/${mx}/${my}.pbf`, 'Tile')?.url.startsWith('swissbase://'), true, 'outside base rewritten'],
    [ask(`${R}/14/${ox}/${oy}.pbf`, 'Tile')?.url.startsWith('swissbase://'), true, 'outside relief rewritten'],
    [ask(`${PH}/14/${ox}/${oy}.jpeg`, 'Tile')?.url, `swissphoto://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/${ox}/${oy}.jpeg`, 'outside photo exact URL'],
    [ask(`${PH}/5/16/11.jpeg`, 'Tile')?.url.startsWith('swissphoto://'), true, 'coarse photo rewritten'],
  ]);
  more = false;
  checkFn((u: string) => ask(u, 'Tile'), [[`${V}/14/${kx}/${ky}.pbf`, undefined], [`${PH}/14/${ox}/${oy}.jpeg`, undefined], [`${V}/14/${ox}/${oy}.pbf`, undefined]], 'Swiss-only baseRequests');
}

{
  const realFetch = globalThis.fetch, realNow = Date.now, asked: string[] = [];
  let up = false, now = 1e12, given = 0;
  Date.now = () => now;
  globalThis.fetch = ((u: string) => (asked.push(String(u)), up ? Promise.resolve(new Response(JSON.stringify({ tiles: ['https://tiles.example/planet/week1/{z}/{x}/{y}.pbf'] }))) : Promise.reject(new TypeError('Failed to fetch')))) as typeof fetch;
  const err = (p: Promise<unknown>) => p.then(() => null, (e: unknown) => e as Error);
  assert.ok(await err(outsideTiles()) && await err(outsideTiles()) && await err(outsideTiles()), 'initial + backoff failures reject');
  now += OUTSIDE_RETRY_MS - 1; assert.ok(await err(outsideTiles()) && asked.length === 1, 'no request before backoff elapses');
  now += 2; assert.ok(await err(outsideTiles()) && (asked.length as number) === 2, 'retry after backoff');
  up = true; now += OUTSIDE_RETRY_MS + 1;
  const url1 = await outsideTiles(), c1 = await outsideTiles(), c2 = await outsideTiles(), againUrl = await outsideTiles(true);
  checkEq([[url1, 'https://tiles.example/planet/week1/{z}/{x}/{y}.pbf', 'TileJSON resolves'], [c1, url1, 'cached 1'], [c2, url1, 'cached 2'], [againUrl.includes('week1'), true, 'forced refresh'], [asked.length, 4, '4 requests'], [asked[3].endsWith('?again'), true, '?again appended']]);
  mock.timers.enable({ apis: ['setTimeout'] });
  globalThis.fetch = ((u: string, init?: RequestInit) => (asked.push(String(u)), new Promise((_, fail) => init?.signal?.addEventListener('abort', () => { given++; fail(new DOMException('aborted', 'AbortError')); })))) as typeof fetch;
  now += OUTSIDE_RETRY_MS + 1;
  const hanging = err(outsideTiles(true));
  mock.timers.tick(OUTSIDE_ADDRESS_WAIT_MS - 1); assert.strictEqual(given, 0, 'not aborted before timeout');
  mock.timers.tick(2);
  const gave = await hanging;
  checkEq([[!!gave, true, 'fails after timeout'], [given, 1, 'aborted once'], [gave?.name !== 'AbortError', true, 'not AbortError'], [!!(await err(outsideTiles())), true, 'backoff engaged'], [asked.length, 5, 'no extra req during backoff']]);
  mock.timers.reset(); globalThis.fetch = realFetch; Date.now = realNow;
}

// ---- outside style, satellite, dark mode, MVT withoutInside ----
{
  type Style = maplibregl.StyleSpecification; type Any = Record<string, any>;
  const BASE = 'base_v1.0.0';
  const style = {
    version: 8, glyphs: 'https://vectortiles.geo.admin.ch/fonts/{fontstack}/{range}.pbf', sprite: 'https://vectortiles.geo.admin.ch/styles/x/sprite/sprite',
    sources: { [BASE]: { type: 'vector', tiles: [`${V}/{z}/{x}/{y}.pbf`], minzoom: 0, maxzoom: 14 }, relief: { type: 'vector', tiles: [`${R}/{z}/{x}/{y}.pbf`], maxzoom: 12 } },
    layers: [
      { id: 'background', type: 'background', paint: { 'background-color': '#f8f8f8' } }, { id: 'hillshade_light', type: 'fill', source: 'relief', 'source-layer': 'hillshade', paint: { 'fill-color': '#fff' } },
      { id: 'landcover', type: 'fill', source: BASE, 'source-layer': 'landcover', filter: ['in', ['get', 'class'], ['literal', ['forest', 'grass']]], paint: { 'fill-color': '#dfe8d5' } },
      { id: 'contour_line', type: 'line', source: BASE, 'source-layer': 'contour_line', paint: { 'line-color': '#ccc' } }, { id: 'hazard', type: 'fill', source: BASE, 'source-layer': 'landuse', paint: { 'fill-color': '#f00' } },
      { id: 'water', type: 'fill', source: BASE, 'source-layer': 'water', paint: { 'fill-color': '#d1dde9' } },
      { id: 'road_casing', type: 'line', source: BASE, 'source-layer': 'transportation', filter: ['all', ['in', 'class', 'motorway', 'primary'], ['!=', 'brunnel', 'tunnel']], paint: { 'line-color': '#bbb' } },
      { id: 'road_fill', type: 'line', source: BASE, 'source-layer': 'transportation', filter: ['all', ['==', ['get', 'class'], 'motorway'], ['<=', ['get', 'is_route'], 6]], paint: { 'line-color': '#fff' } },
      { id: 'building', type: 'fill', source: BASE, 'source-layer': 'building', minzoom: 13, paint: { 'fill-color': '#e2e2e2' } },
      { id: 'road_number', type: 'symbol', source: BASE, 'source-layer': 'transportation_name', layout: { 'text-field': '{ref}', 'icon-image': 'box_white_grey_casing_{ref_length}' }, paint: { 'text-color': '#333' } },
      { id: 'poi_stop', type: 'symbol', source: BASE, 'source-layer': 'poi', filter: ['in', ['get', 'subclass'], ['literal', ['railway_station', 'subway_stop', 'tram_stop']]], layout: { 'text-field': ['get', 'name'] }, paint: { 'text-color': '#c00', 'text-opacity': ['step', ['zoom'], 0, 14, 1] } },
      { id: 'lake_name', type: 'symbol', source: BASE, 'source-layer': 'water_name', layout: { 'text-field': ['get', 'name'] }, paint: { 'text-color': '#369' } },
      { id: 'place_city', type: 'symbol', source: BASE, 'source-layer': 'place', layout: { 'text-field': ['get', 'name'], 'text-size': ['step', ['get', 'population'], 12, 50000, 16] }, paint: { 'text-color': '#222', 'text-halo-color': '#fff' } },
    ],
  } as unknown as Style;
  const before = JSON.stringify(style), whole = withOutside(style), ids = whole.layers.map((l) => l.id), L = (id: string, s = whole) => s.layers.find((l) => l.id === id) as Any;
  const out = whole.sources[OUTSIDE_SOURCE] as Any, mask = L(SWISS_GROUND), roadFillLast = L('out_road_fill').filter.at(-1) as Any, roadCasingLast = L('out_road_casing').filter.at(-1) as Any;
  const none = { version: 8, sources: {}, layers: [{ id: 'background', type: 'background' }] } as unknown as Style, sat = structuredClone(style) as Any;
  sat.sources.photos = { type: 'raster', tiles: [`${PH}/{z}/{x}/{y}.jpeg`] };
  sat.layers = [{ id: 'background', type: 'background', paint: { 'background-color': '#999' } }, { id: 'photos', type: 'raster', source: 'photos' }, ...sat.layers.slice(6)];
  const satOut = withOutside(sat as Style), satWhole = withOutside(sat as Style, whole), dark = makeDarkStyle(whole);

  checkFn(swissId, [['out_road_fill', 'road_fill'], ['road_fill', 'road_fill'], ['outline', 'outline']], 'swissId');
  checkFn(hiddenInDark, [['out_hillshade_light', true], ['out_contour_line', true], ['out_water', false], [SWISS_GROUND, false]], 'hiddenInDark');
  checkEq([
    [JSON.stringify(style), before, 'does not mutate input'], [swissSource(style), BASE, 'swissSource'], [Object.keys(whole.sources).length, 3, '3 sources'],
    [out.type, 'vector', 'outside vector'], [out.maxzoom, OUTSIDE.maxzoom, 'outside maxzoom'], [whole.glyphs, style.glyphs, 'glyphs'], [whole.sprite, style.sprite, 'sprite'],
    [ids.indexOf('out_poi_stop') > ids.indexOf('out_lake_name') && ids.indexOf('poi_stop') < ids.indexOf('lake_name'), true, 'stop labels after water names'],
    [ids.includes('out_contour_line') || ids.includes('out_hazard') || ids.includes('out_hillshade_light'), false, 'skipped layers omitted'],
    [whole.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX)).every((l) => (l as Any).source === OUTSIDE_SOURCE), true, 'all outside use OUTSIDE_SOURCE'],
    [JSON.stringify(L('out_landcover').filter).includes('"forest","grass","wood","garden","village_green"'), true, 'out_landcover classes'],
    [JSON.stringify(L('out_road_fill')).includes('is_route'), false, 'drops is_route'], [JSON.stringify(L('out_road_fill').filter).includes('"motorway","trunk"'), true, 'includes trunk'],
    [roadFillLast[1][2][1].includes('motorway_construction'), true, 'excludes motorway_construction'],
    [roadCasingLast[0] === '!in' && roadCasingLast[1] === 'class' && roadCasingLast.includes('primary_construction') && L('out_road_casing').filter.length === 4, true, 'legacy road_casing'],
    [JSON.stringify(L('out_poi_stop').filter).includes('["station","subway","tram_stop"]'), true, 'transit subclasses'], ['symbol-sort-key' in L('poi_stop').layout, false, 'poi_stop no sort key'],
    [!JSON.stringify(L('out_place_city')).includes('population') && JSON.stringify(L('out_place_city')).includes('"rank"'), true, 'place_city uses rank'],
    [outsideStopLayers(style).length, 0, 'plain style no outside stops'], [withOutside(whole), whole, 'idempotent'], [withOutside(none), none, 'no-op without swisstopo'],
    [(satWhole.layers[0] as Any).paint['background-color'], '#f8f8f8', 'sat adopts background'], [(satOut.layers[0] as Any).paint['background-color'], '#999', 'sat keeps background'],
    [L(SWISS_GROUND, dark).paint['fill-color'], L('background', dark).paint['background-color'], 'dark SWISS_GROUND matches bg'], [L(SWISS_GROUND, dark).paint['fill-color'] !== '#f8f8f8', true, 'darkened'],
    [L('out_road_number', dark).layout['icon-image'], 'rn|{ref_length}|dark', 'dark out road_number'], [L('road_number', dark).layout['icon-image'], 'rn|{ref_length}|dark', 'dark in road_number'],
  ]);
  checkDeep([
    [whole.sources[BASE], style.sources[BASE], 'base source'], [whole.sources.relief, style.sources.relief, 'relief source'], [out.tiles, [`${OUTSIDE_SCHEME}://{z}/{x}/{y}`], 'outside tiles'],
    [ids, ['background', 'out_landcover', 'out_water', 'out_road_casing', 'out_road_fill', 'out_building', SWISS_GROUND, 'hillshade_light', 'landcover', 'contour_line', 'hazard', 'water', 'road_casing', 'road_fill', 'building', 'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city'], 'layer order'],
    [whole.layers.filter((l) => !l.id.startsWith(OUTSIDE_PREFIX) && l.id !== SWISS_GROUND), style.layers, 'swisstopo preserved'],
    [[mask.type, mask.source, mask['source-layer'], mask.filter, mask.paint], ['fill', BASE, 'administrative_unit', ['in', 'iso_a2', 'CH', 'LI'], { 'fill-color': '#f8f8f8', 'fill-antialias': false }], 'SWISS_GROUND'],
    [roadFillLast, ['!', ['in', ['get', 'class'], ['literal', roadFillLast[1][2][1]]]], 'out_road_fill expr'],
    [L('out_poi_stop').filter.at(-1), ['!=', ['get', 'class'], 'castle'], 'excludes castles'],
    [L('out_poi_stop').layout['symbol-sort-key'], ['match', ['get', 'class'], ['railway', 'bus'], 0, 1], 'sort key'],
    [L('out_poi_stop').layout['text-field'], ['step', ['zoom'], '', 14, ['get', 'name']], 'hides text <z14'], [L('poi_stop').layout['text-field'], ['get', 'name'], 'poi_stop text-field'],
    [outsideStopLayers(whole), ['out_poi_stop'], 'outsideStopLayers'], [satWhole.sources.photos, sat.sources.photos, 'photos source'],
    [satOut.layers.map((l) => l.id), ['background', 'out_road_casing', 'out_road_fill', 'out_building', 'photos', 'road_casing', 'road_fill', 'building', 'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city'], 'sat without base'],
    [satWhole.layers.map((l) => l.id), ['background', 'out_landcover', 'out_water', 'out_road_casing', 'out_road_fill', 'out_building', 'photos', 'road_casing', 'road_fill', 'building', 'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city'], 'sat with base'],
    [L('out_water', satWhole), L('out_water'), 'sat light water'], [L('out_water', withOutside(sat as Style, dark)), L('out_water', dark), 'sat dark water'],
  ]);
  for (const id of ['water', 'road_casing', 'road_fill', 'building', 'place_city', 'poi_stop']) {
    assert.deepStrictEqual(L('out_' + id, dark).paint, L(id, dark).paint, `dark paint matches for ${id}`);
    assert.notDeepStrictEqual(L(id, dark).paint, L(id).paint, `dark paint differs from light for ${id}`);
  }
}

// ---- MVT withoutInside ----
{
  const feat = (t: 1 | 2 | 3, pts: [number, number][], id: number) => field(2, [0x08, ...varint(id), ...field(2, [0, 0]), 0x18, t, ...field(4, geom(pts, t === 3))]);
  const lyr = (name: string, fs: number[][], ext = 4096) => field(3, [...field(1, str(name)), ...fs.flat(), ...field(3, str('k')), ...field(4, field(1, str('v'))), 0x28, ...varint(ext), 0x78, 2]);
  const ptIn: [number, number] = [500, 500], ptOut: [number, number] = [3000, 500], box50 = (p: [number, number]): [number, number][] => [p, [p[0] + 50, p[1]], [p[0] + 50, p[1] + 50], [p[0], p[1] + 50]];
  const rdIn: [number, number][] = [[100, 100], [1000, 100], [3900, 100]], rdOut: [number, number][] = [[100, 200], [3000, 200], [3900, 200]];
  const ls = { tr: lyr('transportation', [feat(2, rdIn, 1), feat(2, rdOut, 2)]), wa: lyr('water', [feat(3, box50(ptIn), 3)]), poi: lyr('poi', [feat(1, [ptIn], 4), feat(1, [ptOut], 5), feat(1, [[1000, 3000]], 6)]), pl: lyr('place', [feat(1, [ptIn], 7)]), tn: lyr('transportation_name', [feat(2, rdIn, 8), feat(2, rdOut, 9)]), bl: lyr('building', [feat(3, box50(ptIn), 10), feat(3, box50(ptOut), 11)]), hn: lyr('housenumber', [feat(1, [[1000, 1000]], 12), feat(1, [[6000, 1000]], 13)], 8192) };
  const tile = new Uint8Array(Object.values(ls).flat()), want = new Uint8Array([...ls.tr, ...ls.wa, ...lyr('poi', [feat(1, [ptOut], 5)]), ...lyr('place', []), ...lyr('transportation_name', [feat(2, rdOut, 9)]), ...lyr('building', [feat(3, box50(ptOut), 11)]), ...lyr('housenumber', [feat(1, [[6000, 1000]], 13)], 8192)]);
  const cut = withoutInside(tile, half, 4096);
  checkDeep([[[...cut], [...want], 'withoutInside strips inside'], [[...withoutInside(want, half, 4096)], [...want], 'idempotent']]);
  checkEq([[withoutInside(tile, [], 4096), tile, 'no rings'], [withoutInside(new Uint8Array([...ls.tr, ...ls.wa]), half, 4096).length, ls.tr.length + ls.wa.length, 'unclipped preserved'], [tileRings(cut, 'building', 'k', new Set(['v'])).rings.length, 1, 'readable MVT']]);
}

// ---- map regions & map-start cleanLocation ----
{
  checkFn(inCoverage, [[IN.Bern, true], [IN.Vaduz, true], [OUT.Berlin, false], [OUT.Wien, false], [PARIS, false]], 'default inCoverage');
  checkFn(cleanLocation, [[IN.Bern, IN.Bern], [OUT.Berlin, null], [[7.4], null], ['x', null], [[NaN, 47], null]], 'default cleanLocation');
  checkEq([[swissOnly(), true, 'Swiss-only'], [regions().length, 1, '1 region']]);
  checkDeep([[coverageBounds(), [[5.7, 45.6], [10.7, 48]], 'Swiss bounds'], [mapLimits(), { maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 }, 'Swiss mapLimits']]);

  let heard = 0;
  const stop = onRegions(() => heard++);
  metaRegions({ regions: [mkReg('ch', 5.7, 45.6, 10.7, 48), mkReg('by', 9, 47.3, 13.8, 50.6)] });
  checkEq([[heard, 1, 'notified CH+BY'], [swissOnly(), false, 'not Swiss-only'], [inCoverage(OUT['München']), true, 'Munich in CH+BY'], [inCoverage(OUT.Berlin), false, 'Berlin out of CH+BY']]);
  checkDeep([[regions().map((r) => r.id), ['ch', 'by'], 'CH+BY ids'], [regions()[1].bounds, [[9, 47.3], [13.8, 50.6]], 'BY bounds'], [coverageBounds(), [[5.7, 45.6], [13.8, 50.6]], 'CH+BY bounds']]);
  metaRegions({ regions: [] }); metaRegions(null); stop();
  checkEq([[heard, 2, 'empty notifies once, null ignores'], [swissOnly(), true, 'back to Swiss-only'], [regions().length, 1, '1 region']]);

  metaRegions({ regions: [mkReg('ch', 5.7, 45.6, 10.7, 48), mkReg('de', 5.8, 47.2, 15.1, 55.1), mkReg('at', 9.5, 46.3, 17.2, 49.1)] });
  checkFn(inCoverage, [[IN.Bern, true], [IN.Vaduz, true], [OUT.Berlin, true], [OUT.Wien, true], [OUT.Hamburg, true], [OUT['München'], true], [OUT.Innsbruck, true], [PARIS, false]], 'DACH inCoverage');
  const [[w, s], [e, n]] = coverageBounds(), dach = mapLimits(), widthPx = ((e - w) / 360) * 512 * 2 ** dach.minZoom;
  assert.deepStrictEqual([w, s, e, n], [5.7, 45.6, 17.2, 55.1], 'DACH bounds');
  checkEq([
    [cleanLocation(OUT.Berlin), OUT.Berlin, 'Berlin cleanLocation'], [cleanLocation(OUT.Wien), OUT.Wien, 'Wien cleanLocation'],
    [dach.maxBounds[0][0] < w && dach.maxBounds[0][1] < s && dach.maxBounds[1][0] > e && dach.maxBounds[1][1] > n, true, 'DACH maxBounds margins'],
    [dach.minZoom < 6 && widthPx <= 360 && widthPx > 180, true, 'DACH minZoom phone width'],
  ]);
  metaRegions({ regions: [] });
  checkEq([[swissOnly(), true, 'reset Swiss-only'], [mapLimits().minZoom, 6, 'reset minZoom 6']]);
}

console.log('map-dach: ok');
