// Tests for src/map-border.ts: where swisstopo's base map has its data, by tile, and the polygons that say so
// (src/vector-lines.ts tileRings(), inRings()). Offline; exit code 1 on any failure.
//
//   node tools/test_map_border.mts
import { allInside, sideAt, sidesIn, swissTileBox, tileSide } from '../src/map-border.ts';
import { inRings, tileRings } from '../src/vector-lines.ts';
import { mock } from 'node:test';
import { OUTSIDE_ADDRESS_WAIT_MS, OUTSIDE_RETRY_MS, baseRequests, inSwissData, outsideTiles, partsOutside } from '../src/map-tiles.ts';
import { tileOf } from '../src/geo.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- places ----
const IN: Record<string, [number, number]> = { 'Bern': [7.4474, 46.948], 'Zürich HB': [8.5402, 47.3782], 'Luzern': [8.31, 47.05], 'Vaduz': [9.521, 47.141],
  'Lausanne': [6.63, 46.52], 'Chur': [9.53, 46.85], 'Bellinzona': [9.02, 46.19], 'Sion': [7.36, 46.23], 'Winterthur': [8.72, 47.5] };
const OUT: Record<string, [number, number]> = { 'Berlin': [13.405, 52.52], 'Wien': [16.373, 48.208], 'München': [11.575, 48.137], 'Hamburg': [9.993, 53.551],
  'Innsbruck': [11.4, 47.26], 'Freiburg im Breisgau': [7.85, 47.995], 'Stuttgart': [9.18, 48.78], 'Milano': [9.19, 45.46], 'Lyon': [4.83, 45.76],
  'Friedrichshafen': [9.48, 47.65], 'Dornbirn': [9.74, 47.41], 'Como': [9.085, 45.81], 'Annecy': [6.13, 45.9], 'Singen': [8.84, 47.76] };
const EDGE: Record<string, [number, number]> = { 'Kreuzlingen/Konstanz': [9.173, 47.657], 'Basel Badischer Bahnhof': [7.607, 47.567], 'Chiasso': [9.03, 45.832],
  'Büsingen (a German enclave)': [8.69, 47.697], 'Campione d\'Italia (an Italian one)': [8.971, 45.968], 'St. Margrethen': [9.63, 47.452], 'Le Locle–Col-des-Roches': [6.72, 47.05] };
for (const [name, ll] of Object.entries(IN)) check(sideAt(ll) === 'in', `${name} is inside (${sideAt(ll)})`);
for (const [name, ll] of Object.entries(OUT)) check(sideAt(ll) === 'out', `${name} is outside (${sideAt(ll)})`);
for (const [name, ll] of Object.entries(EDGE)) check(sideAt(ll) === 'edge', `${name} is on the border (${sideAt(ll)})`);

// ---- tiles of other zooms ----
const [bx, by] = tileOf(IN.Bern, 14);
check(tileSide(15, bx * 2 + 1, by * 2) === 'in' && tileSide(18, bx * 16 + 5, by * 16 + 9) === 'in', 'a finer tile is as the zoom-14 tile it lies in');
check(tileSide(13, bx >> 1, by >> 1) === 'in' && tileSide(11, bx >> 3, by >> 3) === 'in', 'coarser tiles round Bern are inside');
check(tileSide(6, 33, 22) === 'edge' && tileSide(3, 4, 2) === 'edge' && tileSide(0, 0, 0) === 'edge', 'the coarse tiles Switzerland lies in are on the border: both base maps draw them');
check(tileSide(6, 34, 21) === 'out' && tileSide(8, 137, 83) === 'out' && tileSide(10, 550, 335) === 'out', 'the tiles of Berlin are outside at every zoom');
const [kx, ky] = tileOf(EDGE['Kreuzlingen/Konstanz'], 14);
check(tileSide(12, kx >> 2, ky >> 2) === 'edge' && tileSide(10, kx >> 4, ky >> 4) === 'edge', 'a coarser tile with the border in it is on the border');
// every tile of zoom 12: its side follows from the 16 zoom-14 tiles in it
let wrong = 0, sides = { in: 0, out: 0, edge: 0 };
const [x0, y0, x1, y1] = swissTileBox(12);
for (let x = x0 - 1; x <= x1 + 1; x++) for (let y = y0 - 1; y <= y1 + 1; y++) {
  const kids = new Set<string>();
  for (let i = 0; i < 4; i++) for (let j = 0; j < 4; j++) kids.add(tileSide(14, x * 4 + i, y * 4 + j));
  const want = kids.size > 1 ? 'edge' : [...kids][0], got = tileSide(12, x, y);
  sides[got]++;
  if (got !== want) wrong++;
}
check(wrong === 0 && sides.in > 600 && sides.edge > 150 && sides.out > 100, `zoom 12: ${sides.in} tiles inside, ${sides.edge} on the border, ${sides.out} outside round them; ${wrong} wrong`);
check(tileSide(12, x0 - 1, y0) === 'out' && tileSide(12, x1 + 1, y1) === 'out' && tileSide(14, 0, 0) === 'out', 'beyond the table: outside');

// ---- the polygons a tile carries: a made-up tile with a square of "CH", a hole in it, and a square of "DE" ----
const varint = (n: number): number[] => { const out = []; while (n > 127) { out.push((n & 127) | 128); n = Math.floor(n / 128); } out.push(n); return out; };
const field = (f: number, bytes: number[]) => [...varint((f << 3) | 2), ...varint(bytes.length), ...bytes];
const str = (s: string) => [...new TextEncoder().encode(s)];
const zz = (n: number) => (n << 1) ^ (n >> 31);
const ring = (pts: [number, number][], from: [number, number]) => {
  const out = [...varint((1 << 3) | 1), ...varint(zz(pts[0][0] - from[0])), ...varint(zz(pts[0][1] - from[1])), ...varint(((pts.length - 1) << 3) | 2)];
  for (let i = 1; i < pts.length; i++) out.push(...varint(zz(pts[i][0] - pts[i - 1][0])), ...varint(zz(pts[i][1] - pts[i - 1][1])));
  return [...out, ...varint((1 << 3) | 7)];
};
const square = (a: number, b: number): [number, number][] => [[a, a], [b, a], [b, b], [a, b]];
const feature = (valueIndex: number, geometry: number[]) => field(2, [...field(2, [0, valueIndex]), 0x18, 3, ...field(4, geometry)]);
const hole = square(1000, 2000).reverse();
const layer = field(3, [...field(1, str('administrative_unit')),
  ...feature(0, [...ring(square(-128, 3000), [0, 0]), ...ring(hole, [-128, 3000])]),
  ...feature(1, ring(square(3500, 4000), [0, 0])),
  ...field(3, str('iso_a2')), ...field(4, field(1, str('CH'))), ...field(4, field(1, str('DE'))), 0x28, ...varint(4096)]);
const other = field(3, [...field(1, str('water')), ...feature(0, ring(square(0, 10), [0, 0])), ...field(3, str('iso_a2')), ...field(4, field(1, str('CH')))]);
const made = tileRings(new Uint8Array([...other, ...layer]), 'administrative_unit', 'iso_a2', new Set(['CH', 'LI']));
check(made.extent === 4096 && made.rings.length === 2 && made.rings[0].length === 8 && made.rings[0][0] === -128 && made.rings[1][0] === hole[0][0],
  `the rings of the polygons asked for, of that layer only (${made.rings.length} rings)`);
check(inRings(made.rings, 500, 500) && inRings(made.rings, -50, 10) && !inRings(made.rings, 1500, 1500) && !inRings(made.rings, 3700, 3700) && !inRings(made.rings, 3200, 100),
  'inside the square, not in its hole, not in the other country\'s');
check(tileRings(new Uint8Array(0), 'administrative_unit', 'iso_a2', new Set(['CH'])).rings.length === 0, 'an empty tile has none');

// ---- a place in swisstopo's data or not (src/map-tiles.ts): away from the border by the table ----
check(inSwissData(IN.Bern) === true && inSwissData(IN.Vaduz) === true && inSwissData(OUT.Berlin) === false && inSwissData(OUT.Wien) === false, 'Bern and Vaduz are in swisstopo\'s data, Berlin and Vienna are not');
check(inSwissData(EDGE['Kreuzlingen/Konstanz']) === null, 'on the border it is not known before a tile there has come');

// ---- a line's parts outside the border: tile 0/0/0 with Switzerland as its left half ----
{
  const half = [[-128, -128, 2048, -128, 2048, 4224, -128, 4224]]; // (x < 2048 of 4096: west of 0° longitude)
  const parts = (pts: [number, number][]) => partsOutside(pts, half, 4096, 0, 0, 0);
  const near = (a: number, b: number) => Math.abs(a - b) < 0.01; // (a 20° piece halved 12 times: to 0.005°)
  check(parts([[-50, 10], [-20, 10], [-5, 12]]).length === 0, 'a line inside: nothing of it');
  check(JSON.stringify(parts([[5, 10], [20, 10], [50, 12]])) === '[[[5,10],[20,10],[50,12]]]', 'a line outside: all of it');
  const out = parts([[-30, 10], [-10, 10], [10, 10], [30, 10]]);
  check(out.length === 1 && out[0].length === 3 && near(out[0][0][0], 0) && near(out[0][0][1], 10) && out[0][2][0] === 30, `a line that leaves: from where it crosses the border (${out[0]?.[0]?.map((v) => v.toFixed(4))})`);
  const back = parts([[30, 10], [10, 10], [-10, 10], [-30, 20], [-10, 30], [10, 30], [40, 30]]);
  check(back.length === 2 && near(back[0].at(-1)![0], 0) && back[0].length === 3 && near(back[1][0][0], 0) && near(back[1][0][1], 30) && back[1].length === 3,
    'in and out again: two parts, each cut at the border');
  check(parts([[10, 10]]).length === 0 && parts([]).length === 0, 'no line: none');
}

// ---- a view wholly inside: the map has swisstopo's style alone there (src/app/map-view.ts) ----
{
  // a phone's view at zoom 14 is about 1.7 km by 3.6 km; the map asks for half as much again on every side
  const box = (ll: [number, number], km: number, z: number) => { const dx = km / 75, dy = km / 111; return allInside(ll[0] - dx, ll[1] - dy, ll[0] + dx, ll[1] + dy, z); };
  check(box(IN.Bern, 4, 14) && box(IN['Zürich HB'], 4, 14.7) && box(IN.Luzern, 4, 16) && box(IN.Sion, 3, 15), 'a view of Bern, Zürich, Luzern or Sion is whole inside');
  check(box(IN.Bern, 20, 11) && !box(IN.Bern, 120, 8), 'Bern zoomed out to the country is not');
  check(!box(EDGE['Kreuzlingen/Konstanz'], 2, 15) && !box(EDGE['Basel Badischer Bahnhof'], 2, 15) && !box([6.143, 46.205], 4, 14), 'a view of Kreuzlingen, Basel or Geneva is not');
  check(!box(OUT.Berlin, 2, 15) && !box(OUT.Innsbruck, 2, 15), 'nor one beyond the border');
  check(!box(IN['Zürich HB'], 30, 10) && box(IN['Zürich HB'], 8, 12), 'Zürich: not once the Rhine is within reach');
  check(!allInside(-170, -80, 170, 80, 14) && !allInside(8, 47, 7, 46, 14), 'a box of very many tiles, or one turned round, is not said to be inside');
}

// ---- whose map a view shows: the credit line names swisstopo, the outside source, or both (src/app/map-view.ts) ----
{
  const view = (ll: [number, number], km: number) => { const dx = km / 75, dy = km / 111, has = sidesIn(ll[0] - dx, ll[1] - dy, ll[0] + dx, ll[1] + dy); return (has.inside ? 'swiss' : '') + (has.beyond ? '+outside' : ''); };
  check(view(IN.Bern, 2) === 'swiss' && view(IN['Zürich HB'], 2) === 'swiss' && view(IN.Luzern, 2) === 'swiss' && view(IN.Sion, 2) === 'swiss', 'a view of Bern, Zürich, Luzern or Sion: swisstopo alone');
  check(view(IN.Bern, 30) === 'swiss' && view(IN.Luzern, 40) === 'swiss', 'Bern or Luzern from far up, with the border not in the view: still swisstopo alone');
  check(view(OUT.Berlin, 2) === '+outside' && view(OUT.Innsbruck, 2) === '+outside' && view(OUT.Berlin, 40) === '+outside', 'a view of Berlin or Innsbruck: the outside map alone');
  check(view(EDGE['Kreuzlingen/Konstanz'], 2) === 'swiss+outside' && view(EDGE['Basel Badischer Bahnhof'], 2) === 'swiss+outside', 'a view of Konstanz or Basel: both');
  check(view(IN.Bern, 150) === 'swiss+outside' && view(OUT.Berlin, 700) === 'swiss+outside', 'Bern zoomed out to the country, and Berlin to the continent: both');
  for (const [name, ll] of Object.entries(IN) as [string, [number, number]][]) check(allInside(ll[0] - 0.75 / 75, ll[1] - 0.75 / 111, ll[0] + 0.75 / 75, ll[1] + 0.75 / 111, 15) === (view(ll, 0.75) === 'swiss'), name + ': swisstopo alone exactly where the view is whole inside');
  const world = sidesIn(-170, -80, 170, 80), turned = sidesIn(8, 47, 7, 46), sea = sidesIn(-30, 40, -20, 45);
  check(world.inside && world.beyond && turned.inside && turned.beyond && !sea.inside && sea.beyond, 'the whole world, or a box turned round: both are named; the Atlantic: the outside map');
}

// ---- which of swisstopo's tiles go through the app (MapLibre's transformRequest) ----
{
  const V = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0', RELIEF = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.relief.vt/v1.0.0';
  const P = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857';
  let more = true;
  const ask = baseRequests(() => more);
  const [ex, ey] = tileOf(EDGE['Kreuzlingen/Konstanz'], 14), [ox, oy] = tileOf(OUT.Berlin, 14), [mx, my] = tileOf(OUT['München'], 14);
  check(ask(`${V}/14/${bx}/${by}.pbf`, 'Tile') === undefined && ask(`${RELIEF}/13/${bx >> 1}/${by >> 1}.pbf`, 'Tile') === undefined && ask(`${P}/16/${bx * 4}/${by * 4}.jpeg`, 'Tile') === undefined,
    'a tile inside Switzerland is asked for as it is: MapLibre fetches it in its worker');
  check(ask(`${V}/14/${ex}/${ey}.pbf`, 'Tile')?.url === `swissbase://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/${ex}/${ey}.pbf`, 'a tile on the border goes through the app');
  check(ask(`${V}/14/${mx}/${my}.pbf`, 'Tile')?.url.startsWith('swissbase://') === true && ask(`${RELIEF}/14/${ox}/${oy}.pbf`, 'Tile')?.url.startsWith('swissbase://') === true,
    'and one beyond it (answered empty there: no request)');
  check(ask(`${P}/14/${ex}/${ey}.jpeg`, 'Tile') === undefined && ask(`${P}/14/${ox}/${oy}.jpeg`, 'Tile')?.url === `swissphoto://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/${ox}/${oy}.jpeg`,
    'a photo on the border as it is, one beyond through the app');
  check(ask(`${P}/5/16/11.jpeg`, 'Tile')?.url.startsWith('swissphoto://') === true, 'and the photos of the coarsest zooms');
  check(ask(`${V}/14/${ex}/${ey}.pbf`, 'Source') === undefined && ask('https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Regular/0-255.pbf', 'Glyphs') === undefined
    && ask('https://tiles.mapterhorn.com/14/8802/5373.webp', 'Tile') === undefined && ask(`https://tiles.openfreemap.org/planet/x/14/${ox}/${oy}.pbf`, 'Tile') === undefined, 'nothing else is touched');
  more = false;
  check(ask(`${V}/14/${ex}/${ey}.pbf`, 'Tile') === undefined && ask(`${P}/14/${ox}/${oy}.jpeg`, 'Tile') === undefined && ask(`${V}/14/${ox}/${oy}.pbf`, 'Tile') === undefined,
    'while the app covers Switzerland alone, every request is as it is');
}

// ---- the outside source's host does not answer: it is not asked once for every tile ----
{
  const realFetch = globalThis.fetch, realNow = Date.now;
  let up = false, now = 1e12;
  const asked: string[] = [];
  Date.now = () => now;
  globalThis.fetch = ((url: string) => {
    asked.push(String(url));
    return up ? Promise.resolve(new Response(JSON.stringify({ tiles: ['https://tiles.example/planet/week1/{z}/{x}/{y}.pbf'] }))) : Promise.reject(new TypeError('Failed to fetch'));
  }) as typeof fetch;
  const fails = (p: Promise<unknown>) => p.then(() => false, () => true);
  const error = (p: Promise<unknown>) => p.then(() => null, (e: unknown) => e as Error);
  check(await fails(outsideTiles()) && asked.length === 1, 'the TileJSON cannot be had: the tile fails');
  check(await fails(outsideTiles()) && await fails(outsideTiles()) && asked.length === 1, 'the next tiles fail at once, without asking again');
  now += OUTSIDE_RETRY_MS - 1;
  check(await fails(outsideTiles()) && asked.length === 1, `… for ${OUTSIDE_RETRY_MS / 1000} s`);
  now += 2;
  check(await fails(outsideTiles()) && asked.length === 2, 'then it is asked for again');
  up = true; now += OUTSIDE_RETRY_MS + 1;
  check(await outsideTiles() === 'https://tiles.example/planet/week1/{z}/{x}/{y}.pbf' && asked.length === 3, 'the host is back: the tiles\' address');
  check(await outsideTiles() === await outsideTiles() && asked.length === 3, 'read once from then on');
  check((await outsideTiles(true)).includes('week1') && asked.length === 4 && asked[3].endsWith('?again'), 'a tile was gone: read anew, past any kept copy');
  // a host that takes the request and never answers
  mock.timers.enable({ apis: ['setTimeout'] });
  let given = 0;
  globalThis.fetch = ((url: string, init?: RequestInit) => {
    asked.push(String(url));
    return new Promise((_, fail) => init?.signal?.addEventListener('abort', () => { given++; fail(new DOMException('aborted', 'AbortError')); }));
  }) as typeof fetch;
  now += OUTSIDE_RETRY_MS + 1;
  const hanging = error(outsideTiles(true));
  mock.timers.tick(OUTSIDE_ADDRESS_WAIT_MS - 1);
  check(given === 0, 'the host takes the request and does not answer: waited for');
  mock.timers.tick(2);
  const gave = await hanging;
  check(!!gave && given === 1, `… ${OUTSIDE_ADDRESS_WAIT_MS / 1000} s, then given up: the tile fails`);
  check(gave?.name !== 'AbortError', 'not as a request the map gave up itself (it would wait for that tile for ever): the map is done with its view');
  check(await fails(outsideTiles()) && asked.length === 5, 'and not asked again at once');
  mock.timers.reset();
  globalThis.fetch = realFetch; Date.now = realNow;
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
