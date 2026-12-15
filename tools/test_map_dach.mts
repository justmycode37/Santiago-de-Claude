// Tests for map borders, outside style/dark/MVT clipping, tile fetching, and map region bounds.
import { mock } from 'node:test';
import { allInside, sideAt, sidesIn, swissTileBox, tileSide } from '../src/map-border.ts';
import { inRings, tileRings, withoutInside } from '../src/vector-lines.ts';
import { OUTSIDE_ADDRESS_WAIT_MS, OUTSIDE_RETRY_MS, baseRequests, inSwissData, outsideTiles, partsOutside } from '../src/map-tiles.ts';
import { OUTSIDE, OUTSIDE_SCHEME, OUTSIDE_SOURCE, SWISS_GROUND, outsideStopLayers, swissSource, withOutside } from '../src/map-outside.ts';
import { OUTSIDE_PREFIX, hiddenInDark, makeDarkStyle, swissId } from '../src/map-style.ts';
import { coverageBounds, inCoverage, mapLimits, metaRegions, onRegions, regions, swissOnly } from '../src/regions.ts';
import { cleanLocation } from '../src/map-start.ts';
import { tileOf } from '../src/geo.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const vi = (n: number): number[] => { const o = []; while (n > 127) { o.push((n & 127) | 128); n = Math.floor(n / 128); } o.push(n); return o; };
const fld = (f: number, b: number[]) => [...vi((f << 3) | 2), ...vi(b.length), ...b];
const str = (s: string) => [...new TextEncoder().encode(s)];
const zz = (n: number) => (n << 1) ^ (n >> 31);
const geom = (pts: [number, number][], close: boolean, from: [number, number] = [0, 0]) => {
  const o = [...vi((1 << 3) | 1), ...vi(zz(pts[0][0] - from[0])), ...vi(zz(pts[0][1] - from[1]))];
  if (pts.length > 1) o.push(...vi(((pts.length - 1) << 3) | 2));
  for (let i = 1; i < pts.length; i++) o.push(...vi(zz(pts[i][0] - pts[i - 1][0])), ...vi(zz(pts[i][1] - pts[i - 1][1])));
  return close ? [...o, ...vi((1 << 3) | 7)] : o;
};

// ---- map border, zooms, allInside, sidesIn, baseRequests, outsideTiles ----
const P = {
  bern: [7.4474, 46.948], zh: [8.5402, 47.3782], lu: [8.31, 47.05], vaduz: [9.521, 47.141], ls: [6.63, 46.52], chur: [9.53, 46.85], bell: [9.02, 46.19], sion: [7.36, 46.23], win: [8.72, 47.5],
  berlin: [13.405, 52.52], wien: [16.373, 48.208], muc: [11.575, 48.137], hh: [9.993, 53.551], ibk: [11.4, 47.26], fr: [7.85, 47.995], str: [9.18, 48.78], mi: [9.19, 45.46], ly: [4.83, 45.76], fn: [9.48, 47.65], do: [9.74, 47.41], co: [9.085, 45.81], an: [6.13, 45.9], si: [8.84, 47.76],
  kn: [9.173, 47.657], bs: [7.607, 47.567], chi: [9.03, 45.832], bues: [8.69, 47.697], camp: [8.971, 45.968], stmg: [9.63, 47.452], locle: [6.72, 47.05], paris: [2.35, 48.86],
} as Record<string, [number, number]>;
const IN = [P.bern, P.zh, P.lu, P.vaduz, P.ls, P.chur, P.bell, P.sion, P.win];
const OUT = [P.berlin, P.wien, P.muc, P.hh, P.ibk, P.fr, P.str, P.mi, P.ly, P.fn, P.do, P.co, P.an, P.si];
const EDGE = [P.kn, P.bs, P.chi, P.bues, P.camp, P.stmg, P.locle];
check(IN.every((p) => sideAt(p) === 'in') && OUT.every((p) => sideAt(p) === 'out') && EDGE.every((p) => sideAt(p) === 'edge'), 'sideAt: inside, outside, border/enclaves');

const [bx, by] = tileOf(P.bern, 14), [kx, ky] = tileOf(P.kn, 14), [ox, oy] = tileOf(P.berlin, 14), [mx, my] = tileOf(P.muc, 14);
check(tileSide(15, bx * 2 + 1, by * 2) === 'in' && tileSide(18, bx * 16 + 5, by * 16 + 9) === 'in' && tileSide(13, bx >> 1, by >> 1) === 'in' && tileSide(11, bx >> 3, by >> 3) === 'in', 'Bern tiles in across zooms');
check(tileSide(6, 33, 22) === 'edge' && tileSide(3, 4, 2) === 'edge' && tileSide(0, 0, 0) === 'edge' && tileSide(12, kx >> 2, ky >> 2) === 'edge' && tileSide(10, kx >> 4, ky >> 4) === 'edge', 'coarse & border tiles are edge');
check(tileSide(6, 34, 21) === 'out' && tileSide(8, 137, 83) === 'out' && tileSide(10, 550, 335) === 'out' && tileSide(14, 0, 0) === 'out', 'Berlin & out-of-box tiles are out');
const [x0, y0, x1, y1] = swissTileBox(12);
let wrong = 0, sides = { in: 0, out: 0, edge: 0 };
for (let x = x0 - 1; x <= x1 + 1; x++) for (let y = y0 - 1; y <= y1 + 1; y++) {
  const kids = new Set<string>();
  for (let i = 0; i < 4; i++) for (let j = 0; j < 4; j++) kids.add(tileSide(14, x * 4 + i, y * 4 + j));
  const got = tileSide(12, x, y); sides[got]++; if (got !== (kids.size > 1 ? 'edge' : [...kids][0])) wrong++;
}
check(wrong === 0 && sides.in > 600 && sides.edge > 150 && sides.out > 100 && tileSide(12, x0 - 1, y0) === 'out' && tileSide(12, x1 + 1, y1) === 'out', 'zoom 12 matches zoom-14 children');

const sq = (a: number, b: number): [number, number][] => [[a, a], [b, a], [b, b], [a, b]];
const hole = sq(1000, 2000).reverse();
const fPoly = (v: number, g: number[]) => fld(2, [...fld(2, [0, v]), 0x18, 3, ...fld(4, g)]);
const made = tileRings(new Uint8Array([
  ...fld(3, [...fld(1, str('water')), ...fPoly(0, geom(sq(0, 10), true)), ...fld(3, str('iso_a2')), ...fld(4, fld(1, str('CH')))]),
  ...fld(3, [...fld(1, str('administrative_unit')), ...fPoly(0, [...geom(sq(-128, 3000), true), ...geom(hole, true, [-128, 3000])]), ...fPoly(1, geom(sq(3500, 4000), true)), ...fld(3, str('iso_a2')), ...fld(4, fld(1, str('CH'))), ...fld(4, fld(1, str('DE'))), 0x28, ...vi(4096)]),
]), 'administrative_unit', 'iso_a2', new Set(['CH', 'LI']));
check(made.extent === 4096 && made.rings.length === 2 && made.rings[0][0] === -128 && made.rings[1][0] === hole[0][0] && inRings(made.rings, 500, 500) && inRings(made.rings, -50, 10) && !inRings(made.rings, 1500, 1500) && !inRings(made.rings, 3700, 3700) && !inRings(made.rings, 3200, 100) && !tileRings(new Uint8Array(0), 'administrative_unit', 'iso_a2', new Set(['CH'])).rings.length, 'tileRings & inRings with hole + other layer');
check(inSwissData(P.bern) === true && inSwissData(P.vaduz) === true && inSwissData(P.berlin) === false && inSwissData(P.wien) === false && inSwissData(P.kn) === null, 'inSwissData inside/outside/border');

const half = [[-128, -128, 2048, -128, 2048, 4224, -128, 4224]];
const parts = (pts: [number, number][]) => partsOutside(pts, half, 4096, 0, 0, 0);
const near = (a: number, b: number) => Math.abs(a - b) < 0.01;
const pOut = parts([[-30, 10], [-10, 10], [10, 10], [30, 10]]), pBack = parts([[30, 10], [10, 10], [-10, 10], [-30, 20], [-10, 30], [10, 30], [40, 30]]);
check(!parts([[-50, 10], [-20, 10], [-5, 12]]).length && same(parts([[5, 10], [20, 10], [50, 12]]), [[[5, 10], [20, 10], [50, 12]]])
  && pOut.length === 1 && pOut[0].length === 3 && near(pOut[0][0][0], 0) && near(pOut[0][0][1], 10) && pOut[0][2][0] === 30
  && pBack.length === 2 && near(pBack[0].at(-1)![0], 0) && near(pBack[1][0][0], 0) && near(pBack[1][0][1], 30) && !parts([[10, 10]]).length && !parts([]).length, 'partsOutside clips lines at border');

const box = (ll: [number, number], km: number, z: number) => allInside(ll[0] - km / 75, ll[1] - km / 111, ll[0] + km / 75, ll[1] + km / 111, z);
const view = (ll: [number, number], km: number) => { const h = sidesIn(ll[0] - km / 75, ll[1] - km / 111, ll[0] + km / 75, ll[1] + km / 111); return (h.inside ? 's' : '') + (h.beyond ? '+o' : ''); };
check(box(P.bern, 4, 14) && box(P.zh, 4, 14.7) && box(P.lu, 4, 16) && box(P.sion, 3, 15) && box(P.bern, 20, 11) && !box(P.bern, 120, 8)
  && !box(P.kn, 2, 15) && !box(P.bs, 2, 15) && !box([6.143, 46.205], 4, 14) && !box(P.berlin, 2, 15) && !box(P.ibk, 2, 15)
  && !box(P.zh, 30, 10) && box(P.zh, 8, 12) && !allInside(-170, -80, 170, 80, 14) && !allInside(8, 47, 7, 46, 14), 'allInside views');
check(view(P.bern, 2) === 's' && view(P.bern, 30) === 's' && view(P.lu, 40) === 's' && view(P.berlin, 2) === '+o' && view(P.ibk, 2) === '+o'
  && view(P.kn, 2) === 's+o' && view(P.bs, 2) === 's+o' && view(P.bern, 150) === 's+o' && view(P.berlin, 700) === 's+o'
  && IN.every((ll) => box(ll, 0.75, 15) === (view(ll, 0.75) === 's'))
  && sidesIn(-170, -80, 170, 80).inside && sidesIn(-170, -80, 170, 80).beyond && sidesIn(8, 47, 7, 46).inside && sidesIn(8, 47, 7, 46).beyond && !sidesIn(-30, 40, -20, 45).inside && sidesIn(-30, 40, -20, 45).beyond, 'sidesIn attribution');

const V = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0', R = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.relief.vt/v1.0.0', PH = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857';
let more = true; const ask = baseRequests(() => more);
check(!ask(`${V}/14/${bx}/${by}.pbf`, 'Tile') && !ask(`${R}/13/${bx >> 1}/${by >> 1}.pbf`, 'Tile') && !ask(`${PH}/16/${bx * 4}/${by * 4}.jpeg`, 'Tile')
  && ask(`${V}/14/${kx}/${ky}.pbf`, 'Tile')?.url === `swissbase://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/${kx}/${ky}.pbf`
  && ask(`${V}/14/${mx}/${my}.pbf`, 'Tile')?.url.startsWith('swissbase://') === true && ask(`${R}/14/${ox}/${oy}.pbf`, 'Tile')?.url.startsWith('swissbase://') === true
  && !ask(`${PH}/14/${kx}/${ky}.jpeg`, 'Tile') && ask(`${PH}/14/${ox}/${oy}.jpeg`, 'Tile')?.url.startsWith('swissphoto://') === true && ask(`${PH}/5/16/11.jpeg`, 'Tile')?.url.startsWith('swissphoto://') === true
  && !ask(`${V}/14/${kx}/${ky}.pbf`, 'Source') && !ask('https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Regular/0-255.pbf', 'Glyphs') && !ask('https://tiles.mapterhorn.com/14/8802/5373.webp', 'Tile') && !ask(`https://tiles.openfreemap.org/planet/x/14/${ox}/${oy}.pbf`, 'Tile'), 'baseRequests rewrites border/outside tiles only');
more = false;
check(!ask(`${V}/14/${kx}/${ky}.pbf`, 'Tile') && !ask(`${PH}/14/${ox}/${oy}.jpeg`, 'Tile') && !ask(`${V}/14/${ox}/${oy}.pbf`, 'Tile'), 'baseRequests untouched in swiss-only mode');

const realFetch = globalThis.fetch, realNow = Date.now;
let up = false, now = 1e12, given = 0; const asked: string[] = [];
Date.now = () => now;
globalThis.fetch = ((u: string) => { asked.push(String(u)); return up ? Promise.resolve(new Response(JSON.stringify({ tiles: ['https://tiles.example/planet/week1/{z}/{x}/{y}.pbf'] }))) : Promise.reject(new TypeError('fail')); }) as typeof fetch;
const err = (p: Promise<unknown>) => p.then(() => null, (e: unknown) => e as Error);
check(!!await err(outsideTiles()) && !!await err(outsideTiles()) && asked.length === 1, 'outsideTiles backoff on failure');
now += OUTSIDE_RETRY_MS - 1; check(!!await err(outsideTiles()) && asked.length === 1, 'outsideTiles still in backoff');
now += 2; check(!!await err(outsideTiles()) && asked.length === 2, 'outsideTiles retries after backoff');
up = true; now += OUTSIDE_RETRY_MS + 1;
const tileUrl = await outsideTiles(), cachedUrl = await outsideTiles(), n3 = asked.length, againUrl = await outsideTiles(true);
check(tileUrl === 'https://tiles.example/planet/week1/{z}/{x}/{y}.pbf' && tileUrl === cachedUrl && n3 === 3 && asked.length === 4 && againUrl.includes('week1') && asked[3].endsWith('?again'), 'outsideTiles caches and refreshes with ?again');
mock.timers.enable({ apis: ['setTimeout'] });
globalThis.fetch = ((u: string, init?: RequestInit) => { asked.push(String(u)); return new Promise((_, f) => init?.signal?.addEventListener('abort', () => { given++; f(new DOMException('aborted', 'AbortError')); })); }) as typeof fetch;
now += OUTSIDE_RETRY_MS + 1;
const hanging = err(outsideTiles(true));
mock.timers.tick(OUTSIDE_ADDRESS_WAIT_MS - 1); const beforeTimeout = given;
mock.timers.tick(2); const gave = await hanging;
check(beforeTimeout === 0 && !!gave && given === 1 && gave.name !== 'AbortError' && !!await err(outsideTiles()) && asked.length === 5, 'outsideTiles times out as non-AbortError and backs off');
mock.timers.reset(); globalThis.fetch = realFetch; Date.now = realNow;

// ---- outside style, satellite, dark mode, MVT withoutInside ----
type Style = maplibregl.StyleSpecification; type Any = Record<string, any>;
const BASE = 'base_v1.0.0';
const style = {
  version: 8, glyphs: 'https://vectortiles.geo.admin.ch/fonts/{fontstack}/{range}.pbf', sprite: 'https://vectortiles.geo.admin.ch/styles/x/sprite/sprite',
  sources: { [BASE]: { type: 'vector', tiles: [`${V}/{z}/{x}/{y}.pbf`], minzoom: 0, maxzoom: 14 }, relief: { type: 'vector', tiles: [`${R}/{z}/{x}/{y}.pbf`], maxzoom: 12 } },
  layers: [
    { id: 'background', type: 'background', paint: { 'background-color': '#f8f8f8' } },
    { id: 'hillshade_light', type: 'fill', source: 'relief', 'source-layer': 'hillshade', paint: { 'fill-color': '#fff' } },
    { id: 'landcover', type: 'fill', source: BASE, 'source-layer': 'landcover', filter: ['in', ['get', 'class'], ['literal', ['forest', 'grass']]], paint: { 'fill-color': '#dfe8d5' } },
    { id: 'contour_line', type: 'line', source: BASE, 'source-layer': 'contour_line', paint: { 'line-color': '#ccc' } },
    { id: 'hazard', type: 'fill', source: BASE, 'source-layer': 'landuse', paint: { 'fill-color': '#f00' } },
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
const before = JSON.stringify(style), whole = withOutside(style), ids = whole.layers.map((l) => l.id);
const L = (id: string, s = whole) => s.layers.find((l) => l.id === id) as Any;
check(JSON.stringify(style) === before && swissSource(style) === BASE && same(whole.sources[BASE], style.sources[BASE]) && same(whole.sources.relief, style.sources.relief)
  && Object.keys(whole.sources).length === 3 && (whole.sources[OUTSIDE_SOURCE] as Any).maxzoom === OUTSIDE.maxzoom && same((whole.sources[OUTSIDE_SOURCE] as Any).tiles, [`${OUTSIDE_SCHEME}://{z}/{x}/{y}`])
  && whole.glyphs === style.glyphs && whole.sprite === style.sprite, 'withOutside preserves swisstopo sources & adds outside source');
check(same(ids, ['background', 'out_landcover', 'out_water', 'out_road_casing', 'out_road_fill', 'out_building', SWISS_GROUND,
  'hillshade_light', 'landcover', 'contour_line', 'hazard', 'water', 'road_casing', 'road_fill', 'building',
  'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city'])
  && same(whole.layers.filter((l) => !l.id.startsWith(OUTSIDE_PREFIX) && l.id !== SWISS_GROUND), style.layers)
  && whole.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX)).every((l) => (l as Any).source === OUTSIDE_SOURCE), 'withOutside layer order & swisstopo immutability');
const mask = L(SWISS_GROUND);
check(mask.source === BASE && mask['source-layer'] === 'administrative_unit' && same(mask.filter, ['in', 'iso_a2', 'CH', 'LI']) && mask.paint['fill-color'] === '#f8f8f8' && mask.paint['fill-antialias'] === false
  && JSON.stringify(L('out_landcover').filter).includes('"forest","grass","wood","garden","village_green"')
  && !JSON.stringify(L('out_road_fill').filter).includes('is_route') && JSON.stringify(L('out_road_fill').filter).includes('"motorway","trunk"')
  && (L('out_road_fill').filter.at(-1)[1][2][1] as string[]).includes('motorway_construction')
  && L('out_road_casing').filter.at(-1)[0] === '!in' && L('out_road_casing').filter.at(-1).includes('primary_construction') && L('out_road_casing').filter.length === 4
  && JSON.stringify(L('out_poi_stop').filter).includes('["station","subway","tram_stop"]')
  && same(L('out_poi_stop').filter.at(-1), ['!=', ['get', 'class'], 'castle'])
  && same(L('out_poi_stop').layout['symbol-sort-key'], ['match', ['get', 'class'], ['railway', 'bus'], 0, 1]) && !('symbol-sort-key' in L('poi_stop').layout)
  && same(L('out_poi_stop').layout['text-field'], ['step', ['zoom'], '', 14, ['get', 'name']]) && same(L('poi_stop').layout['text-field'], ['get', 'name'])
  && !JSON.stringify(L('out_place_city')).includes('population') && JSON.stringify(L('out_place_city')).includes('"rank"')
  && same(outsideStopLayers(whole), ['out_poi_stop']) && !outsideStopLayers(style).length && withOutside(whole) === whole, 'withOutside schema rewrites & idempotency');
const none = { version: 8, sources: {}, layers: [{ id: 'background', type: 'background' }] } as unknown as Style;
check(withOutside(none) === none, 'withOutside no-op without swisstopo source');

const sat = structuredClone(style) as Any;
sat.sources.photos = { type: 'raster', tiles: [`${PH}/{z}/{x}/{y}.jpeg`] };
sat.layers = [{ id: 'background', type: 'background', paint: { 'background-color': '#999' } }, { id: 'photos', type: 'raster', source: 'photos' }, ...sat.layers.slice(6)];
const satOut = withOutside(sat as Style), satWhole = withOutside(sat as Style, whole), dark = makeDarkStyle(whole);
check(same(satOut.layers.map((l) => l.id), ['background', 'out_road_casing', 'out_road_fill', 'out_building', 'photos', 'road_casing', 'road_fill', 'building', 'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city'])
  && same(satWhole.layers.map((l) => l.id), ['background', 'out_landcover', 'out_water', 'out_road_casing', 'out_road_fill', 'out_building', 'photos', 'road_casing', 'road_fill', 'building', 'out_road_number', 'out_lake_name', 'out_poi_stop', 'out_place_city', 'road_number', 'poi_stop', 'lake_name', 'place_city'])
  && same(L('out_water', satWhole), L('out_water')) && same(L('out_water', withOutside(sat as Style, dark)), L('out_water', dark))
  && (satWhole.layers[0] as Any).paint['background-color'] === '#f8f8f8' && (satOut.layers[0] as Any).paint['background-color'] === '#999' && same(satWhole.sources.photos, sat.sources.photos), 'satellite withOutside plain/dark');
check(swissId('out_road_fill') === 'road_fill' && swissId('road_fill') === 'road_fill' && swissId('outline') === 'outline'
  && hiddenInDark('out_hillshade_light') && hiddenInDark('out_contour_line') && !hiddenInDark('out_water') && !hiddenInDark(SWISS_GROUND)
  && L(SWISS_GROUND, dark).paint['fill-color'] === L('background', dark).paint['background-color'] && L(SWISS_GROUND, dark).paint['fill-color'] !== '#f8f8f8'
  && ['water', 'road_casing', 'road_fill', 'building', 'place_city', 'poi_stop'].every((id) => same(L('out_' + id, dark).paint, L(id, dark).paint) && !same(L(id, dark).paint, L(id).paint))
  && L('out_road_number', dark).layout['icon-image'] === 'rn|{ref_length}|dark' && L('road_number', dark).layout['icon-image'] === 'rn|{ref_length}|dark', 'dark style mirrors swisstopo colors');

const feat = (t: 1 | 2 | 3, pts: [number, number][], id: number) => fld(2, [0x08, ...vi(id), ...fld(2, [0, 0]), 0x18, t, ...fld(4, geom(pts, t === 3))]);
const lyr = (name: string, fs: number[][], ext = 4096) => fld(3, [...fld(1, str(name)), ...fs.flat(), ...fld(3, str('k')), ...fld(4, fld(1, str('v'))), 0x28, ...vi(ext), 0x78, 2]);
const ptIn: [number, number] = [500, 500], ptOut: [number, number] = [3000, 500], box50 = (p: [number, number]): [number, number][] => [p, [p[0] + 50, p[1]], [p[0] + 50, p[1] + 50], [p[0], p[1] + 50]];
const rdIn: [number, number][] = [[100, 100], [1000, 100], [3900, 100]], rdOut: [number, number][] = [[100, 200], [3000, 200], [3900, 200]];
const ls = {
  tr: lyr('transportation', [feat(2, rdIn, 1), feat(2, rdOut, 2)]), wa: lyr('water', [feat(3, box50(ptIn), 3)]),
  poi: lyr('poi', [feat(1, [ptIn], 4), feat(1, [ptOut], 5), feat(1, [[1000, 3000]], 6)]), pl: lyr('place', [feat(1, [ptIn], 7)]),
  tn: lyr('transportation_name', [feat(2, rdIn, 8), feat(2, rdOut, 9)]), bl: lyr('building', [feat(3, box50(ptIn), 10), feat(3, box50(ptOut), 11)]),
  hn: lyr('housenumber', [feat(1, [[1000, 1000]], 12), feat(1, [[6000, 1000]], 13)], 8192),
};
const tile = new Uint8Array(Object.values(ls).flat());
const want = new Uint8Array([...ls.tr, ...ls.wa, ...lyr('poi', [feat(1, [ptOut], 5)]), ...lyr('place', []), ...lyr('transportation_name', [feat(2, rdOut, 9)]), ...lyr('building', [feat(3, box50(ptOut), 11)]), ...lyr('housenumber', [feat(1, [[6000, 1000]], 13)], 8192)]);
const cut = withoutInside(tile, half, 4096);
check(same([...cut], [...want]) && withoutInside(tile, [], 4096) === tile && withoutInside(new Uint8Array([...ls.tr, ...ls.wa]), half, 4096).length === ls.tr.length + ls.wa.length
  && same([...withoutInside(want, half, 4096)], [...want]) && tileRings(cut, 'building', 'k', new Set(['v'])).rings.length === 1, 'withoutInside clips border tile layers accurately');

// ---- map regions & map-start cleanLocation ----
check(swissOnly() && regions().length === 1 && same(coverageBounds(), [[5.7, 45.6], [10.7, 48]])
  && inCoverage(P.bern) && inCoverage(P.vaduz) && !inCoverage(P.berlin) && !inCoverage(P.wien) && !inCoverage(P.paris)
  && same(mapLimits(), { maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 })
  && cleanLocation(P.bern) === P.bern && cleanLocation(P.berlin) === null && cleanLocation([7.4]) === null && cleanLocation('x') === null && cleanLocation([NaN, 47]) === null, 'default Swiss-only region & cleanLocation');
const mkReg = (id: string, w: number, s: number, e: number, n: number) => ({ id, name: id, countries: [id], bounds: { southWest: { lonE7: Math.round(w * 1e7), latE7: Math.round(s * 1e7) }, northEast: { lonE7: Math.round(e * 1e7), latE7: Math.round(n * 1e7) } }, features: ['walk'] });
let heard = 0; const stop = onRegions(() => heard++);
metaRegions({ regions: [mkReg('ch', 5.7, 45.6, 10.7, 48), mkReg('by', 9, 47.3, 13.8, 50.6)] });
check(heard === 1 && !swissOnly() && same(regions().map((r) => r.id), ['ch', 'by']) && inCoverage(P.muc) && !inCoverage(P.berlin) && same(coverageBounds(), [[5.7, 45.6], [13.8, 50.6]]), 'metaRegions expands coverage');
metaRegions({ regions: [] }); metaRegions(null);
check(heard === 2 && swissOnly() && regions().length === 1, 'empty/null meta resets & ignores'); stop();
metaRegions({ regions: [mkReg('ch', 5.7, 45.6, 10.7, 48), mkReg('de', 5.8, 47.2, 15.1, 55.1), mkReg('at', 9.5, 46.3, 17.2, 49.1)] });
const [[w, s], [e, n]] = coverageBounds(), dach = mapLimits(), widthPx = ((e - w) / 360) * 512 * 2 ** dach.minZoom;
check([P.bern, P.vaduz, P.berlin, P.wien, P.hh, P.muc, P.ibk].every(inCoverage) && !inCoverage(P.paris) && cleanLocation(P.berlin) === P.berlin && cleanLocation(P.wien) === P.wien
  && w === 5.7 && s === 45.6 && e === 17.2 && n === 55.1 && dach.maxBounds[0][0] < w && dach.maxBounds[1][0] > e && dach.minZoom < 6 && widthPx <= 360 && widthPx > 180, 'DACH coverage & mapLimits');
metaRegions({ regions: [] }); check(swissOnly() && mapLimits().minZoom === 6, 'reset to Swiss limits');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
