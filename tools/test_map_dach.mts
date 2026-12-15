// Tests for map borders, outside style/dark/MVT clipping, tile fetching, and map region bounds.
import assert from 'node:assert/strict';
import { mock } from 'node:test';
import { allInside, sideAt, sidesIn, swissTileBox, tileSide } from '../src/map-border.ts';
import { inRings, tileRings, withoutInside } from '../src/vector-lines.ts';
import {
  OUTSIDE_ADDRESS_WAIT_MS,
  OUTSIDE_RETRY_MS,
  baseRequests,
  inSwissData,
  outsideTiles,
  partsOutside,
} from '../src/map-tiles.ts';
import {
  OUTSIDE,
  OUTSIDE_SCHEME,
  OUTSIDE_SOURCE,
  SWISS_GROUND,
  outsideStopLayers,
  swissSource,
  withOutside,
} from '../src/map-outside.ts';
import { OUTSIDE_PREFIX, hiddenInDark, makeDarkStyle, swissId } from '../src/map-style.ts';
import { coverageBounds, inCoverage, mapLimits, metaRegions, onRegions, regions, swissOnly } from '../src/regions.ts';
import { cleanLocation } from '../src/map-start.ts';
import { tileOf } from '../src/geo.ts';

function varint(n: number): number[] {
  const out: number[] = [];
  while (n > 127) {
    out.push((n & 127) | 128);
    n = Math.floor(n / 128);
  }
  out.push(n);
  return out;
}

function field(f: number, bytes: number[]): number[] {
  return [...varint((f << 3) | 2), ...varint(bytes.length), ...bytes];
}

function str(s: string): number[] {
  return [...new TextEncoder().encode(s)];
}

function zigzag(n: number): number {
  return (n << 1) ^ (n >> 31);
}

function geom(pts: [number, number][], close: boolean, from: [number, number] = [0, 0]): number[] {
  const out = [
    ...varint((1 << 3) | 1),
    ...varint(zigzag(pts[0][0] - from[0])),
    ...varint(zigzag(pts[0][1] - from[1])),
  ];
  if (pts.length > 1) {
    out.push(...varint(((pts.length - 1) << 3) | 2));
  }
  for (let i = 1; i < pts.length; i++) {
    out.push(
      ...varint(zigzag(pts[i][0] - pts[i - 1][0])),
      ...varint(zigzag(pts[i][1] - pts[i - 1][1])),
    );
  }
  return close ? [...out, ...varint((1 << 3) | 7)] : out;
}

// ---- map border, zooms, allInside, sidesIn, baseRequests, outsideTiles ----
const IN: Record<string, [number, number]> = {
  Bern: [7.4474, 46.948],
  'Zürich HB': [8.5402, 47.3782],
  Luzern: [8.31, 47.05],
  Vaduz: [9.521, 47.141],
  Lausanne: [6.63, 46.52],
  Chur: [9.53, 46.85],
  Bellinzona: [9.02, 46.19],
  Sion: [7.36, 46.23],
  Winterthur: [8.72, 47.5],
};

const OUT: Record<string, [number, number]> = {
  Berlin: [13.405, 52.52],
  Wien: [16.373, 48.208],
  'München': [11.575, 48.137],
  Hamburg: [9.993, 53.551],
  Innsbruck: [11.4, 47.26],
  'Freiburg im Breisgau': [7.85, 47.995],
  Stuttgart: [9.18, 48.78],
  Milano: [9.19, 45.46],
  Lyon: [4.83, 45.76],
  Friedrichshafen: [9.48, 47.65],
  Dornbirn: [9.74, 47.41],
  Como: [9.085, 45.81],
  Annecy: [6.13, 45.9],
  Singen: [8.84, 47.76],
};

const EDGE: Record<string, [number, number]> = {
  'Kreuzlingen/Konstanz': [9.173, 47.657],
  'Basel Badischer Bahnhof': [7.607, 47.567],
  Chiasso: [9.03, 45.832],
  'Büsingen (German enclave)': [8.69, 47.697],
  "Campione d'Italia (Italian enclave)": [8.971, 45.968],
  'St. Margrethen': [9.63, 47.452],
  'Le Locle–Col-des-Roches': [6.72, 47.05],
};

const PARIS: [number, number] = [2.35, 48.86];

for (const [name, ll] of Object.entries(IN)) {
  assert.strictEqual(sideAt(ll), 'in', `${name} is inside`);
}
for (const [name, ll] of Object.entries(OUT)) {
  assert.strictEqual(sideAt(ll), 'out', `${name} is outside`);
}
for (const [name, ll] of Object.entries(EDGE)) {
  assert.strictEqual(sideAt(ll), 'edge', `${name} is on the border`);
}

const [bx, by] = tileOf(IN.Bern, 14);
const [kx, ky] = tileOf(EDGE['Kreuzlingen/Konstanz'], 14);
const [ox, oy] = tileOf(OUT.Berlin, 14);
const [mx, my] = tileOf(OUT['München'], 14);

assert.strictEqual(tileSide(15, bx * 2 + 1, by * 2), 'in', 'Bern zoom-15 child tile is inside');
assert.strictEqual(tileSide(18, bx * 16 + 5, by * 16 + 9), 'in', 'Bern zoom-18 child tile is inside');
assert.strictEqual(tileSide(13, bx >> 1, by >> 1), 'in', 'Bern zoom-13 tile is inside');
assert.strictEqual(tileSide(11, bx >> 3, by >> 3), 'in', 'Bern zoom-11 tile is inside');
assert.strictEqual(tileSide(6, 33, 22), 'edge', 'coarse zoom-6 tile containing Switzerland is edge');
assert.strictEqual(tileSide(3, 4, 2), 'edge', 'coarse zoom-3 tile containing Switzerland is edge');
assert.strictEqual(tileSide(0, 0, 0), 'edge', 'zoom-0 world tile is edge');
assert.strictEqual(tileSide(12, kx >> 2, ky >> 2), 'edge', 'Konstanz zoom-12 tile is edge');
assert.strictEqual(tileSide(10, kx >> 4, ky >> 4), 'edge', 'Konstanz zoom-10 tile is edge');
assert.strictEqual(tileSide(6, 34, 21), 'out', 'Berlin zoom-6 tile is outside');
assert.strictEqual(tileSide(8, 137, 83), 'out', 'Berlin zoom-8 tile is outside');
assert.strictEqual(tileSide(10, 550, 335), 'out', 'Berlin zoom-10 tile is outside');

{
  const [x0, y0, x1, y1] = swissTileBox(12);
  let wrong = 0;
  const sides = { in: 0, out: 0, edge: 0 };
  for (let x = x0 - 1; x <= x1 + 1; x++) {
    for (let y = y0 - 1; y <= y1 + 1; y++) {
      const kids = new Set<string>();
      for (let i = 0; i < 4; i++) {
        for (let j = 0; j < 4; j++) {
          kids.add(tileSide(14, x * 4 + i, y * 4 + j));
        }
      }
      const want = kids.size > 1 ? 'edge' : [...kids][0];
      const got = tileSide(12, x, y);
      sides[got]++;
      if (got !== want) wrong++;
    }
  }
  assert.strictEqual(wrong, 0, 'every zoom-12 tile matches its 16 zoom-14 children');
  assert.ok(sides.in > 600, 'zoom-12 inside tile count > 600');
  assert.ok(sides.edge > 150, 'zoom-12 edge tile count > 150');
  assert.ok(sides.out > 100, 'zoom-12 outside tile count > 100');
  assert.strictEqual(tileSide(12, x0 - 1, y0), 'out', 'west of Swiss zoom-12 box is outside');
  assert.strictEqual(tileSide(12, x1 + 1, y1), 'out', 'east of Swiss zoom-12 box is outside');
  assert.strictEqual(tileSide(14, 0, 0), 'out', 'origin tile outside table is outside');
}

// ---- tileRings, inRings, malformed MVT bytes, inSwissData ----
{
  const sq = (a: number, b: number): [number, number][] => [[a, a], [b, a], [b, b], [a, b]];
  const hole = sq(1000, 2000).reverse();
  const fPoly = (v: number, g: number[]) => field(2, [...field(2, [0, v]), 0x18, 3, ...field(4, g)]);
  const otherLayer = field(3, [
    ...field(1, str('water')),
    ...fPoly(0, geom(sq(0, 10), true)),
    ...field(3, str('iso_a2')),
    ...field(4, field(1, str('CH'))),
  ]);
  const adminLayer = field(3, [
    ...field(1, str('administrative_unit')),
    ...fPoly(0, [...geom(sq(-128, 3000), true), ...geom(hole, true, [-128, 3000])]),
    ...fPoly(1, geom(sq(3500, 4000), true)),
    ...field(3, str('iso_a2')),
    ...field(4, field(1, str('CH'))),
    ...field(4, field(1, str('DE'))),
    0x28,
    ...varint(4096),
  ]);
  const made = tileRings(new Uint8Array([...otherLayer, ...adminLayer]), 'administrative_unit', 'iso_a2', new Set(['CH', 'LI']));
  assert.strictEqual(made.extent, 4096, 'tileRings reads layer extent');
  assert.strictEqual(made.rings.length, 2, 'tileRings extracts outer ring and hole');
  assert.strictEqual(made.rings[0].length, 8, 'outer square ring has 4 xy pairs (8 coords)');
  assert.strictEqual(made.rings[0][0], -128, 'outer ring preserves negative buffer coordinates');
  assert.strictEqual(made.rings[1][0], hole[0][0], 'hole ring starts at expected vertex');
  assert.strictEqual(inRings(made.rings, 500, 500), true, 'point inside outer ring');
  assert.strictEqual(inRings(made.rings, -50, 10), true, 'point inside negative buffer area');
  assert.strictEqual(inRings(made.rings, 1500, 1500), false, 'point inside hole is excluded');
  assert.strictEqual(inRings(made.rings, 3700, 3700), false, 'DE polygon is excluded');
  assert.strictEqual(inRings(made.rings, 3200, 100), false, 'point outside polygons is excluded');
  assert.strictEqual(
    tileRings(new Uint8Array(0), 'administrative_unit', 'iso_a2', new Set(['CH'])).rings.length,
    0,
    'empty tile yields no rings',
  );

  // Malformed feature tags (1-byte tags followed by trailing 0x03) must return 0 rings, not throw
  const malformed = new Uint8Array([0x1a, 0x09, 0x0a, 0x01, 0x78, 0x12, 0x04, 0x12, 0x01, 0x00, 0x03]);
  assert.deepStrictEqual(
    tileRings(malformed, 'x', 'k', new Set(['v'])).rings,
    [],
    'malformed tags bytes in tileRings return no rings without throwing',
  );

  assert.strictEqual(inSwissData(IN.Bern), true, 'Bern is in Swiss data');
  assert.strictEqual(inSwissData(IN.Vaduz), true, 'Vaduz is in Swiss data');
  assert.strictEqual(inSwissData(OUT.Berlin), false, 'Berlin is outside Swiss data');
  assert.strictEqual(inSwissData(OUT.Wien), false, 'Wien is outside Swiss data');
  assert.strictEqual(inSwissData(EDGE['Kreuzlingen/Konstanz']), null, 'border tile returns null before tile load');
}

// ---- partsOutside line clipping ----
const half = [[-128, -128, 2048, -128, 2048, 4224, -128, 4224]];
{
  const parts = (pts: [number, number][]) => partsOutside(pts, half, 4096, 0, 0, 0);
  const near = (a: number, b: number) => Math.abs(a - b) < 0.01;

  assert.strictEqual(parts([[-50, 10], [-20, 10], [-5, 12]]).length, 0, 'line wholly inside yields no parts');
  assert.deepStrictEqual(
    parts([[5, 10], [20, 10], [50, 12]]),
    [[[5, 10], [20, 10], [50, 12]]],
    'line wholly outside is kept verbatim',
  );
  const out = parts([[-30, 10], [-10, 10], [10, 10], [30, 10]]);
  assert.strictEqual(out.length, 1, 'line exiting once yields one part');
  assert.strictEqual(out[0].length, 3, 'exiting line part has crossing + 2 outside vertices');
  assert.ok(near(out[0][0][0], 0) && near(out[0][0][1], 10), 'exiting line starts at border crossing');
  assert.strictEqual(out[0][2][0], 30, 'exiting line ends at original outside endpoint');

  const back = parts([[30, 10], [10, 10], [-10, 10], [-30, 20], [-10, 30], [10, 30], [40, 30]]);
  assert.strictEqual(back.length, 2, 'line entering and re-exiting yields two parts');
  assert.strictEqual(back[0].length, 3, 'first clipped section has 3 vertices');
  assert.ok(near(back[0].at(-1)![0], 0), 'first clipped section ends on border');
  assert.strictEqual(back[1].length, 3, 'second clipped section has 3 vertices');
  assert.ok(near(back[1][0][0], 0) && near(back[1][0][1], 30), 'second clipped section starts on border');

  assert.strictEqual(parts([[10, 10]]).length, 0, 'single point yields no line parts');
  assert.strictEqual(parts([]).length, 0, 'empty line yields no line parts');
}

// ---- allInside & sidesIn views ----
{
  const box = (ll: [number, number], km: number, z: number) =>
    allInside(ll[0] - km / 75, ll[1] - km / 111, ll[0] + km / 75, ll[1] + km / 111, z);
  const view = (ll: [number, number], km: number) => {
    const h = sidesIn(ll[0] - km / 75, ll[1] - km / 111, ll[0] + km / 75, ll[1] + km / 111);
    return (h.inside ? 'swiss' : '') + (h.beyond ? '+outside' : '');
  };

  assert.strictEqual(box(IN.Bern, 4, 14), true, 'allInside: Bern 4 km z14');
  assert.strictEqual(box(IN['Zürich HB'], 4, 14.7), true, 'allInside: Zürich HB 4 km z14.7');
  assert.strictEqual(box(IN.Luzern, 4, 16), true, 'allInside: Luzern 4 km z16');
  assert.strictEqual(box(IN.Sion, 3, 15), true, 'allInside: Sion 3 km z15');
  assert.strictEqual(box(IN.Bern, 20, 11), true, 'allInside: Bern 20 km z11');
  assert.strictEqual(box(IN.Bern, 120, 8), false, 'allInside: Bern 120 km z8 crosses border');
  assert.strictEqual(box(EDGE['Kreuzlingen/Konstanz'], 2, 15), false, 'allInside: Konstanz is not all inside');
  assert.strictEqual(box(EDGE['Basel Badischer Bahnhof'], 2, 15), false, 'allInside: Basel Bad Bf is not all inside');
  assert.strictEqual(box([6.143, 46.205], 4, 14), false, 'allInside: Geneva 4 km is not all inside');
  assert.strictEqual(box(OUT.Berlin, 2, 15), false, 'allInside: Berlin is outside');
  assert.strictEqual(box(OUT.Innsbruck, 2, 15), false, 'allInside: Innsbruck is outside');
  assert.strictEqual(box(IN['Zürich HB'], 30, 10), false, 'allInside: Zürich 30 km reaches Rhine border');
  assert.strictEqual(box(IN['Zürich HB'], 8, 12), true, 'allInside: Zürich 8 km z12 stays inside');
  assert.strictEqual(allInside(-170, -80, 170, 80, 14), false, 'allInside: world box is false');
  assert.strictEqual(allInside(8, 47, 7, 46, 14), false, 'allInside: inverted box is false');

  assert.strictEqual(view(IN.Bern, 2), 'swiss', 'sidesIn: Bern 2 km is swisstopo alone');
  assert.strictEqual(view(IN['Zürich HB'], 2), 'swiss', 'sidesIn: Zürich 2 km is swisstopo alone');
  assert.strictEqual(view(IN.Luzern, 2), 'swiss', 'sidesIn: Luzern 2 km is swisstopo alone');
  assert.strictEqual(view(IN.Sion, 2), 'swiss', 'sidesIn: Sion 2 km is swisstopo alone');
  assert.strictEqual(view(IN.Bern, 30), 'swiss', 'sidesIn: Bern 30 km is swisstopo alone');
  assert.strictEqual(view(IN.Luzern, 40), 'swiss', 'sidesIn: Luzern 40 km is swisstopo alone');
  assert.strictEqual(view(OUT.Berlin, 2), '+outside', 'sidesIn: Berlin 2 km is outside alone');
  assert.strictEqual(view(OUT.Innsbruck, 2), '+outside', 'sidesIn: Innsbruck 2 km is outside alone');
  assert.strictEqual(view(OUT.Berlin, 40), '+outside', 'sidesIn: Berlin 40 km is outside alone');
  assert.strictEqual(view(EDGE['Kreuzlingen/Konstanz'], 2), 'swiss+outside', 'sidesIn: Konstanz 2 km shows both');
  assert.strictEqual(view(EDGE['Basel Badischer Bahnhof'], 2), 'swiss+outside', 'sidesIn: Basel 2 km shows both');
  assert.strictEqual(view(IN.Bern, 150), 'swiss+outside', 'sidesIn: Bern 150 km shows both');
  assert.strictEqual(view(OUT.Berlin, 700), 'swiss+outside', 'sidesIn: Berlin 700 km shows both');

  for (const [name, ll] of Object.entries(IN)) {
    assert.strictEqual(
      box(ll, 0.75, 15),
      view(ll, 0.75) === 'swiss',
      `${name}: allInside matches sidesIn swiss-only`,
    );
  }
  const world = sidesIn(-170, -80, 170, 80);
  const turned = sidesIn(8, 47, 7, 46);
  const sea = sidesIn(-30, 40, -20, 45);
  assert.deepStrictEqual(world, { inside: true, beyond: true }, 'world box attributes both');
  assert.deepStrictEqual(turned, { inside: true, beyond: true }, 'inverted box attributes both');
  assert.deepStrictEqual(sea, { inside: false, beyond: true }, 'Atlantic box attributes outside only');
}

// ---- baseRequests ----
const V = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0';
const R = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.relief.vt/v1.0.0';
const PH = 'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857';
{
  let more = true;
  const ask = baseRequests(() => more);
  assert.strictEqual(ask(`${V}/14/${bx}/${by}.pbf`, 'Tile'), undefined, 'inside base tile untouched (undefined)');
  assert.strictEqual(ask(`${R}/13/${bx >> 1}/${by >> 1}.pbf`, 'Tile'), undefined, 'inside relief tile untouched (undefined)');
  assert.strictEqual(ask(`${PH}/16/${bx * 4}/${by * 4}.jpeg`, 'Tile'), undefined, 'inside photo tile untouched (undefined)');
  assert.strictEqual(
    ask(`${V}/14/${kx}/${ky}.pbf`, 'Tile')?.url,
    `swissbase://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/${kx}/${ky}.pbf`,
    'border base tile rewritten to swissbase://',
  );
  assert.strictEqual(
    ask(`${V}/14/${mx}/${my}.pbf`, 'Tile')?.url.startsWith('swissbase://'),
    true,
    'outside base tile rewritten to swissbase://',
  );
  assert.strictEqual(
    ask(`${R}/14/${ox}/${oy}.pbf`, 'Tile')?.url.startsWith('swissbase://'),
    true,
    'outside relief tile rewritten to swissbase://',
  );
  assert.strictEqual(ask(`${PH}/14/${kx}/${ky}.jpeg`, 'Tile'), undefined, 'border photo tile untouched (undefined)');
  assert.strictEqual(
    ask(`${PH}/14/${ox}/${oy}.jpeg`, 'Tile')?.url,
    `swissphoto://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/${ox}/${oy}.jpeg`,
    'outside photo tile rewritten to exact swissphoto:// URL',
  );
  assert.strictEqual(
    ask(`${PH}/5/16/11.jpeg`, 'Tile')?.url.startsWith('swissphoto://'),
    true,
    'coarse zoom photo tile rewritten to swissphoto://',
  );
  assert.strictEqual(ask(`${V}/14/${kx}/${ky}.pbf`, 'Source'), undefined, 'non-Tile resource type untouched');
  assert.strictEqual(
    ask('https://vectortiles.geo.admin.ch/fonts/Frutiger%20Neue%20Regular/0-255.pbf', 'Glyphs'),
    undefined,
    'glyphs request untouched',
  );
  assert.strictEqual(ask('https://tiles.mapterhorn.com/14/8802/5373.webp', 'Tile'), undefined, 'terrain tile untouched');
  assert.strictEqual(
    ask(`https://tiles.openfreemap.org/planet/x/14/${ox}/${oy}.pbf`, 'Tile'),
    undefined,
    'OpenFreeMap tile untouched',
  );

  more = false;
  assert.strictEqual(ask(`${V}/14/${kx}/${ky}.pbf`, 'Tile'), undefined, 'Swiss-only: border base tile untouched');
  assert.strictEqual(ask(`${PH}/14/${ox}/${oy}.jpeg`, 'Tile'), undefined, 'Swiss-only: outside photo tile untouched');
  assert.strictEqual(ask(`${V}/14/${ox}/${oy}.pbf`, 'Tile'), undefined, 'Swiss-only: outside base tile untouched');
}

// ---- outsideTiles backoff, caching, refresh, and timeout ----
{
  const realFetch = globalThis.fetch;
  const realNow = Date.now;
  let up = false;
  let now = 1e12;
  let given = 0;
  const asked: string[] = [];
  Date.now = () => now;
  globalThis.fetch = ((u: string) => {
    asked.push(String(u));
    return up
      ? Promise.resolve(new Response(JSON.stringify({ tiles: ['https://tiles.example/planet/week1/{z}/{x}/{y}.pbf'] })))
      : Promise.reject(new TypeError('Failed to fetch'));
  }) as typeof fetch;

  const err = (p: Promise<unknown>) => p.then(() => null, (e: unknown) => e as Error);
  assert.ok(await err(outsideTiles()), 'initial TileJSON failure rejects');
  assert.strictEqual(asked.length, 1, 'initial failure made 1 request');
  assert.ok(await err(outsideTiles()), 'immediate retry rejects from backoff');
  assert.ok(await err(outsideTiles()), 'second immediate retry rejects from backoff');
  assert.strictEqual(asked.length, 1, 'repeated failures during backoff make no extra requests');

  now += OUTSIDE_RETRY_MS - 1;
  assert.ok(await err(outsideTiles()), 'still rejected just before backoff ends');
  assert.strictEqual(asked.length, 1, 'no request before backoff window elapses');

  now += 2;
  assert.ok(await err(outsideTiles()), 'retry after backoff still fails while down');
  assert.strictEqual(asked.length, 2, 'retry after backoff triggers second request');

  up = true;
  now += OUTSIDE_RETRY_MS + 1;
  const url1 = await outsideTiles();
  assert.strictEqual(url1, 'https://tiles.example/planet/week1/{z}/{x}/{y}.pbf', 'TileJSON resolves once host is up');
  assert.strictEqual(asked.length, 3, 'successful TileJSON fetch is request 3');

  const url2 = await outsideTiles();
  const url3 = await outsideTiles();
  assert.strictEqual(url2, url1, 'cached TileJSON URL returned');
  assert.strictEqual(url3, url1, 'subsequent call returns same cached URL');
  assert.strictEqual(asked.length, 3, 'cached calls make no additional requests');

  const againUrl = await outsideTiles(true);
  assert.ok(againUrl.includes('week1'), 'forced refresh returns tile template');
  assert.strictEqual(asked.length, 4, 'forced refresh triggers request 4');
  assert.ok(asked[3].endsWith('?again'), 'forced refresh appends ?again cache buster');

  mock.timers.enable({ apis: ['setTimeout'] });
  globalThis.fetch = ((u: string, init?: RequestInit) => {
    asked.push(String(u));
    return new Promise((_, fail) =>
      init?.signal?.addEventListener('abort', () => {
        given++;
        fail(new DOMException('aborted', 'AbortError'));
      }),
    );
  }) as typeof fetch;
  now += OUTSIDE_RETRY_MS + 1;
  const hanging = err(outsideTiles(true));
  mock.timers.tick(OUTSIDE_ADDRESS_WAIT_MS - 1);
  assert.strictEqual(given, 0, 'hanging request not aborted before timeout');
  mock.timers.tick(2);
  const gave = await hanging;
  assert.ok(gave, 'hanging request fails after timeout');
  assert.strictEqual(given, 1, 'hanging request aborted once at timeout');
  assert.notStrictEqual(gave.name, 'AbortError', 'timeout error is not AbortError');
  assert.ok(await err(outsideTiles()), 'timeout engages backoff');
  assert.strictEqual(asked.length, 5, 'backed-off call after timeout makes no extra request');
  mock.timers.reset();
  globalThis.fetch = realFetch;
  Date.now = realNow;
}

// ---- outside style, satellite, dark mode, MVT withoutInside ----
{
  type Style = maplibregl.StyleSpecification;
  type Any = Record<string, any>;
  const BASE = 'base_v1.0.0';
  const style = {
    version: 8,
    glyphs: 'https://vectortiles.geo.admin.ch/fonts/{fontstack}/{range}.pbf',
    sprite: 'https://vectortiles.geo.admin.ch/styles/x/sprite/sprite',
    sources: {
      [BASE]: { type: 'vector', tiles: [`${V}/{z}/{x}/{y}.pbf`], minzoom: 0, maxzoom: 14 },
      relief: { type: 'vector', tiles: [`${R}/{z}/{x}/{y}.pbf`], maxzoom: 12 },
    },
    layers: [
      { id: 'background', type: 'background', paint: { 'background-color': '#f8f8f8' } },
      { id: 'hillshade_light', type: 'fill', source: 'relief', 'source-layer': 'hillshade', paint: { 'fill-color': '#fff' } },
      {
        id: 'landcover',
        type: 'fill',
        source: BASE,
        'source-layer': 'landcover',
        filter: ['in', ['get', 'class'], ['literal', ['forest', 'grass']]],
        paint: { 'fill-color': '#dfe8d5' },
      },
      { id: 'contour_line', type: 'line', source: BASE, 'source-layer': 'contour_line', paint: { 'line-color': '#ccc' } },
      { id: 'hazard', type: 'fill', source: BASE, 'source-layer': 'landuse', paint: { 'fill-color': '#f00' } },
      { id: 'water', type: 'fill', source: BASE, 'source-layer': 'water', paint: { 'fill-color': '#d1dde9' } },
      {
        id: 'road_casing',
        type: 'line',
        source: BASE,
        'source-layer': 'transportation',
        filter: ['all', ['in', 'class', 'motorway', 'primary'], ['!=', 'brunnel', 'tunnel']],
        paint: { 'line-color': '#bbb' },
      },
      {
        id: 'road_fill',
        type: 'line',
        source: BASE,
        'source-layer': 'transportation',
        filter: ['all', ['==', ['get', 'class'], 'motorway'], ['<=', ['get', 'is_route'], 6]],
        paint: { 'line-color': '#fff' },
      },
      { id: 'building', type: 'fill', source: BASE, 'source-layer': 'building', minzoom: 13, paint: { 'fill-color': '#e2e2e2' } },
      {
        id: 'road_number',
        type: 'symbol',
        source: BASE,
        'source-layer': 'transportation_name',
        layout: { 'text-field': '{ref}', 'icon-image': 'box_white_grey_casing_{ref_length}' },
        paint: { 'text-color': '#333' },
      },
      {
        id: 'poi_stop',
        type: 'symbol',
        source: BASE,
        'source-layer': 'poi',
        filter: ['in', ['get', 'subclass'], ['literal', ['railway_station', 'subway_stop', 'tram_stop']]],
        layout: { 'text-field': ['get', 'name'] },
        paint: { 'text-color': '#c00', 'text-opacity': ['step', ['zoom'], 0, 14, 1] },
      },
      { id: 'lake_name', type: 'symbol', source: BASE, 'source-layer': 'water_name', layout: { 'text-field': ['get', 'name'] }, paint: { 'text-color': '#369' } },
      {
        id: 'place_city',
        type: 'symbol',
        source: BASE,
        'source-layer': 'place',
        layout: { 'text-field': ['get', 'name'], 'text-size': ['step', ['get', 'population'], 12, 50000, 16] },
        paint: { 'text-color': '#222', 'text-halo-color': '#fff' },
      },
    ],
  } as unknown as Style;

  const before = JSON.stringify(style);
  const whole = withOutside(style);
  const ids = whole.layers.map((l) => l.id);
  const L = (id: string, s = whole) => s.layers.find((l) => l.id === id) as Any;

  assert.strictEqual(JSON.stringify(style), before, 'withOutside does not mutate input style');
  assert.strictEqual(swissSource(style), BASE, 'swissSource identifies swisstopo base source');
  assert.deepStrictEqual(whole.sources[BASE], style.sources[BASE], 'base source preserved verbatim');
  assert.deepStrictEqual(whole.sources.relief, style.sources.relief, 'relief source preserved verbatim');
  assert.strictEqual(Object.keys(whole.sources).length, 3, 'one outside source added');
  const out = whole.sources[OUTSIDE_SOURCE] as Any;
  assert.strictEqual(out.type, 'vector', 'outside source type is vector');
  assert.deepStrictEqual(out.tiles, [`${OUTSIDE_SCHEME}://{z}/{x}/{y}`], 'outside source uses custom scheme');
  assert.strictEqual(out.maxzoom, OUTSIDE.maxzoom, 'outside source maxzoom matches config');
  assert.strictEqual(whole.glyphs, style.glyphs, 'glyphs URL unchanged');
  assert.strictEqual(whole.sprite, style.sprite, 'sprite URL unchanged');

  assert.deepStrictEqual(
    ids,
    [
      'background',
      'out_landcover',
      'out_water',
      'out_road_casing',
      'out_road_fill',
      'out_building',
      SWISS_GROUND,
      'hillshade_light',
      'landcover',
      'contour_line',
      'hazard',
      'water',
      'road_casing',
      'road_fill',
      'building',
      'out_road_number',
      'out_lake_name',
      'out_poi_stop',
      'out_place_city',
      'road_number',
      'poi_stop',
      'lake_name',
      'place_city',
    ],
    'withOutside layer ordering',
  );
  assert.ok(
    ids.indexOf('out_poi_stop') > ids.indexOf('out_lake_name') && ids.indexOf('poi_stop') < ids.indexOf('lake_name'),
    'outside stop labels ordered after water names while swisstopo order is kept',
  );
  assert.strictEqual(ids.includes('out_contour_line'), false, 'no outside contour_line layer');
  assert.strictEqual(ids.includes('out_hazard'), false, 'no outside hazard layer');
  assert.strictEqual(ids.includes('out_hillshade_light'), false, 'no outside hillshade_light layer');
  assert.deepStrictEqual(
    whole.layers.filter((l) => !l.id.startsWith(OUTSIDE_PREFIX) && l.id !== SWISS_GROUND),
    style.layers,
    'swisstopo layers preserved identically',
  );
  assert.strictEqual(
    whole.layers.filter((l) => l.id.startsWith(OUTSIDE_PREFIX)).every((l) => (l as Any).source === OUTSIDE_SOURCE),
    true,
    'every outside layer uses OUTSIDE_SOURCE',
  );

  const mask = L(SWISS_GROUND);
  assert.strictEqual(mask.type, 'fill', 'SWISS_GROUND mask layer is fill');
  assert.strictEqual(mask.source, BASE, 'SWISS_GROUND uses swisstopo base source');
  assert.strictEqual(mask['source-layer'], 'administrative_unit', 'SWISS_GROUND uses administrative_unit');
  assert.deepStrictEqual(mask.filter, ['in', 'iso_a2', 'CH', 'LI'], 'SWISS_GROUND covers CH and LI');
  assert.strictEqual(mask.paint['fill-color'], '#f8f8f8', 'SWISS_GROUND matches background color');
  assert.strictEqual(mask.paint['fill-antialias'], false, 'SWISS_GROUND disables fill-antialias');

  assert.ok(
    JSON.stringify(L('out_landcover').filter).includes('"forest","grass","wood","garden","village_green"'),
    'out_landcover expands landcover classes for OpenMapTiles',
  );
  assert.strictEqual(JSON.stringify(L('out_road_fill')).includes('is_route'), false, 'out_road_fill removes is_route');
  assert.ok(JSON.stringify(L('out_road_fill').filter).includes('"motorway","trunk"'), 'out_road_fill includes trunk class');
  const roadFillLast = L('out_road_fill').filter.at(-1) as Any;
  assert.deepStrictEqual(
    roadFillLast,
    ['!', ['in', ['get', 'class'], ['literal', roadFillLast[1][2][1]]]],
    'out_road_fill excludes construction roads via expression filter',
  );
  assert.ok(roadFillLast[1][2][1].includes('motorway_construction'), 'out_road_fill excludes motorway_construction');
  const roadCasingLast = L('out_road_casing').filter.at(-1) as Any;
  assert.strictEqual(roadCasingLast[0], '!in', 'legacy road_casing filter stays in legacy !in form');
  assert.strictEqual(roadCasingLast[1], 'class', 'legacy road_casing filter checks class');
  assert.ok(roadCasingLast.includes('primary_construction'), 'legacy road_casing filter excludes primary_construction');
  assert.strictEqual(L('out_road_casing').filter.length, 4, 'legacy road_casing filter has 4 elements');

  assert.ok(
    JSON.stringify(L('out_poi_stop').filter).includes('["station","subway","tram_stop"]'),
    'out_poi_stop maps OpenMapTiles transit subclasses',
  );
  assert.deepStrictEqual(L('out_poi_stop').filter.at(-1), ['!=', ['get', 'class'], 'castle'], 'out_poi_stop excludes castles');
  assert.deepStrictEqual(
    L('out_poi_stop').layout['symbol-sort-key'],
    ['match', ['get', 'class'], ['railway', 'bus'], 0, 1],
    'out_poi_stop prioritizes railway/bus labels',
  );
  assert.strictEqual('symbol-sort-key' in L('poi_stop').layout, false, 'swisstopo poi_stop has no symbol-sort-key');
  assert.deepStrictEqual(
    L('out_poi_stop').layout['text-field'],
    ['step', ['zoom'], '', 14, ['get', 'name']],
    'out_poi_stop hides text below zoom 14',
  );
  assert.deepStrictEqual(L('poi_stop').layout['text-field'], ['get', 'name'], 'swisstopo poi_stop text-field unchanged');
  assert.strictEqual(JSON.stringify(L('out_place_city')).includes('population'), false, 'out_place_city drops population');
  assert.ok(JSON.stringify(L('out_place_city')).includes('"rank"'), 'out_place_city sizes places by rank');
  assert.deepStrictEqual(outsideStopLayers(whole), ['out_poi_stop'], 'outsideStopLayers finds out_poi_stop');
  assert.strictEqual(outsideStopLayers(style).length, 0, 'outsideStopLayers is empty on plain swisstopo style');
  assert.strictEqual(withOutside(whole), whole, 'withOutside is idempotent');
  const none = { version: 8, sources: {}, layers: [{ id: 'background', type: 'background' }] } as unknown as Style;
  assert.strictEqual(withOutside(none), none, 'withOutside is no-op without swisstopo source');

  // Satellite and dark styles
  const sat = structuredClone(style) as Any;
  sat.sources.photos = { type: 'raster', tiles: [`${PH}/{z}/{x}/{y}.jpeg`] };
  sat.layers = [
    { id: 'background', type: 'background', paint: { 'background-color': '#999' } },
    { id: 'photos', type: 'raster', source: 'photos' },
    ...sat.layers.slice(6),
  ];
  const satOut = withOutside(sat as Style);
  const satWhole = withOutside(sat as Style, whole);
  const dark = makeDarkStyle(whole);

  assert.deepStrictEqual(
    satOut.layers.map((l) => l.id),
    [
      'background',
      'out_road_casing',
      'out_road_fill',
      'out_building',
      'photos',
      'road_casing',
      'road_fill',
      'building',
      'out_road_number',
      'out_lake_name',
      'out_poi_stop',
      'out_place_city',
      'road_number',
      'poi_stop',
      'lake_name',
      'place_city',
    ],
    'satellite withOutside without plain base',
  );
  assert.deepStrictEqual(
    satWhole.layers.map((l) => l.id),
    [
      'background',
      'out_landcover',
      'out_water',
      'out_road_casing',
      'out_road_fill',
      'out_building',
      'photos',
      'road_casing',
      'road_fill',
      'building',
      'out_road_number',
      'out_lake_name',
      'out_poi_stop',
      'out_place_city',
      'road_number',
      'poi_stop',
      'lake_name',
      'place_city',
    ],
    'satellite withOutside with plain base includes landcover and water beneath photos',
  );
  assert.deepStrictEqual(L('out_water', satWhole), L('out_water'), 'satellite adopts light out_water from plain map');
  assert.deepStrictEqual(
    L('out_water', withOutside(sat as Style, dark)),
    L('out_water', dark),
    'satellite adopts dark out_water from dark map',
  );
  assert.strictEqual((satWhole.layers[0] as Any).paint['background-color'], '#f8f8f8', 'satellite adopts plain map background');
  assert.strictEqual((satOut.layers[0] as Any).paint['background-color'], '#999', 'satellite without plain map keeps its background');
  assert.deepStrictEqual(satWhole.sources.photos, sat.sources.photos, 'satellite photos source untouched');

  assert.strictEqual(swissId('out_road_fill'), 'road_fill', 'swissId strips out_ prefix');
  assert.strictEqual(swissId('road_fill'), 'road_fill', 'swissId keeps swisstopo id');
  assert.strictEqual(swissId('outline'), 'outline', 'swissId leaves non-prefixed id unchanged');
  assert.strictEqual(hiddenInDark('out_hillshade_light'), true, 'out_hillshade_light hidden in dark');
  assert.strictEqual(hiddenInDark('out_contour_line'), true, 'out_contour_line hidden in dark');
  assert.strictEqual(hiddenInDark('out_water'), false, 'out_water visible in dark');
  assert.strictEqual(hiddenInDark(SWISS_GROUND), false, 'SWISS_GROUND visible in dark');
  assert.strictEqual(
    L(SWISS_GROUND, dark).paint['fill-color'],
    L('background', dark).paint['background-color'],
    'dark SWISS_GROUND matches dark background',
  );
  assert.notStrictEqual(L(SWISS_GROUND, dark).paint['fill-color'], '#f8f8f8', 'dark SWISS_GROUND is darkened');
  for (const id of ['water', 'road_casing', 'road_fill', 'building', 'place_city', 'poi_stop']) {
    assert.deepStrictEqual(L('out_' + id, dark).paint, L(id, dark).paint, `dark paint matches inside/outside for ${id}`);
    assert.notDeepStrictEqual(L(id, dark).paint, L(id).paint, `dark paint differs from light paint for ${id}`);
  }
  assert.strictEqual(L('out_road_number', dark).layout['icon-image'], 'rn|{ref_length}|dark', 'dark outside road_number plate');
  assert.strictEqual(L('road_number', dark).layout['icon-image'], 'rn|{ref_length}|dark', 'dark inside road_number plate');
}

// ---- MVT withoutInside ----
{
  const feat = (t: 1 | 2 | 3, pts: [number, number][], id: number) =>
    field(2, [0x08, ...varint(id), ...field(2, [0, 0]), 0x18, t, ...field(4, geom(pts, t === 3))]);
  const lyr = (name: string, fs: number[][], ext = 4096) =>
    field(3, [...field(1, str(name)), ...fs.flat(), ...field(3, str('k')), ...field(4, field(1, str('v'))), 0x28, ...varint(ext), 0x78, 2]);
  const ptIn: [number, number] = [500, 500];
  const ptOut: [number, number] = [3000, 500];
  const box50 = (p: [number, number]): [number, number][] => [p, [p[0] + 50, p[1]], [p[0] + 50, p[1] + 50], [p[0], p[1] + 50]];
  const rdIn: [number, number][] = [[100, 100], [1000, 100], [3900, 100]];
  const rdOut: [number, number][] = [[100, 200], [3000, 200], [3900, 200]];

  const ls = {
    tr: lyr('transportation', [feat(2, rdIn, 1), feat(2, rdOut, 2)]),
    wa: lyr('water', [feat(3, box50(ptIn), 3)]),
    poi: lyr('poi', [feat(1, [ptIn], 4), feat(1, [ptOut], 5), feat(1, [[1000, 3000]], 6)]),
    pl: lyr('place', [feat(1, [ptIn], 7)]),
    tn: lyr('transportation_name', [feat(2, rdIn, 8), feat(2, rdOut, 9)]),
    bl: lyr('building', [feat(3, box50(ptIn), 10), feat(3, box50(ptOut), 11)]),
    hn: lyr('housenumber', [feat(1, [[1000, 1000]], 12), feat(1, [[6000, 1000]], 13)], 8192),
  };
  const tile = new Uint8Array(Object.values(ls).flat());
  const want = new Uint8Array([
    ...ls.tr,
    ...ls.wa,
    ...lyr('poi', [feat(1, [ptOut], 5)]),
    ...lyr('place', []),
    ...lyr('transportation_name', [feat(2, rdOut, 9)]),
    ...lyr('building', [feat(3, box50(ptOut), 11)]),
    ...lyr('housenumber', [feat(1, [[6000, 1000]], 13)], 8192),
  ]);
  const cut = withoutInside(tile, half, 4096);
  assert.deepStrictEqual([...cut], [...want], 'withoutInside strips inside labels/buildings and keeps roads/water/outside');
  assert.strictEqual(withoutInside(tile, [], 4096), tile, 'withoutInside with no rings returns input tile');
  assert.strictEqual(
    withoutInside(new Uint8Array([...ls.tr, ...ls.wa]), half, 4096).length,
    ls.tr.length + ls.wa.length,
    'withoutInside preserves bytes when no layers are clipped',
  );
  assert.deepStrictEqual([...withoutInside(want, half, 4096)], [...want], 'withoutInside is idempotent');
  assert.strictEqual(
    tileRings(cut, 'building', 'k', new Set(['v'])).rings.length,
    1,
    'clipped tile remains valid readable MVT',
  );
}

// ---- map regions & map-start cleanLocation ----
{
  assert.strictEqual(swissOnly(), true, 'default state is Swiss-only');
  assert.strictEqual(regions().length, 1, 'default regions list has Switzerland alone');
  assert.deepStrictEqual(coverageBounds(), [[5.7, 45.6], [10.7, 48]], 'default Swiss coverage bounds');
  assert.strictEqual(inCoverage(IN.Bern), true, 'Bern in default coverage');
  assert.strictEqual(inCoverage(IN.Vaduz), true, 'Vaduz in default coverage');
  assert.strictEqual(inCoverage(OUT.Berlin), false, 'Berlin outside default coverage');
  assert.strictEqual(inCoverage(OUT.Wien), false, 'Wien outside default coverage');
  assert.strictEqual(inCoverage(PARIS), false, 'Paris outside default coverage');
  assert.deepStrictEqual(mapLimits(), { maxBounds: [[4.5, 44.9], [12.2, 48.6]], minZoom: 6 }, 'default Swiss mapLimits');
  assert.strictEqual(cleanLocation(IN.Bern), IN.Bern, 'cleanLocation accepts Bern');
  assert.strictEqual(cleanLocation(OUT.Berlin), null, 'cleanLocation rejects Berlin in Swiss-only mode');
  assert.strictEqual(cleanLocation([7.4]), null, 'cleanLocation rejects 1-element array');
  assert.strictEqual(cleanLocation('x'), null, 'cleanLocation rejects string');
  assert.strictEqual(cleanLocation([NaN, 47]), null, 'cleanLocation rejects NaN coordinate');

  const mkReg = (id: string, w: number, s: number, e: number, n: number) => ({
    id,
    name: id,
    countries: [id],
    bounds: {
      southWest: { lonE7: Math.round(w * 1e7), latE7: Math.round(s * 1e7) },
      northEast: { lonE7: Math.round(e * 1e7), latE7: Math.round(n * 1e7) },
    },
    features: ['walk'],
  });
  let heard = 0;
  const stop = onRegions(() => heard++);

  metaRegions({ regions: [mkReg('ch', 5.7, 45.6, 10.7, 48), mkReg('by', 9, 47.3, 13.8, 50.6)] });
  assert.strictEqual(heard, 1, 'onRegions notified on first meta update');
  assert.strictEqual(swissOnly(), false, 'CH+BY is not Swiss-only');
  assert.deepStrictEqual(regions().map((r) => r.id), ['ch', 'by'], 'regions list updated to CH+BY');
  assert.deepStrictEqual(regions()[1].bounds, [[9, 47.3], [13.8, 50.6]], 'Bavaria region preserves exact bounds');
  assert.strictEqual(inCoverage(OUT['München']), true, 'Munich inside CH+BY coverage');
  assert.strictEqual(inCoverage(OUT.Berlin), false, 'Berlin outside CH+BY coverage');
  assert.deepStrictEqual(coverageBounds(), [[5.7, 45.6], [13.8, 50.6]], 'combined CH+BY coverage bounds');

  metaRegions({ regions: [] });
  assert.strictEqual(heard, 2, 'empty meta regions notifies listener on reset');
  assert.strictEqual(swissOnly(), true, 'empty meta resets to Swiss-only');
  assert.strictEqual(regions().length, 1, 'empty meta restores 1 Swiss region');

  metaRegions(null);
  assert.strictEqual(heard, 2, 'null meta does not re-notify listener');
  assert.strictEqual(swissOnly(), true, 'null meta leaves Swiss-only unchanged');
  stop();

  metaRegions({
    regions: [
      mkReg('ch', 5.7, 45.6, 10.7, 48),
      mkReg('de', 5.8, 47.2, 15.1, 55.1),
      mkReg('at', 9.5, 46.3, 17.2, 49.1),
    ],
  });
  for (const [name, ll] of [
    ['Bern', IN.Bern],
    ['Vaduz', IN.Vaduz],
    ['Berlin', OUT.Berlin],
    ['Wien', OUT.Wien],
    ['Hamburg', OUT.Hamburg],
    ['München', OUT['München']],
    ['Innsbruck', OUT.Innsbruck],
  ] as const) {
    assert.strictEqual(inCoverage(ll), true, `${name} in DACH coverage`);
  }
  assert.strictEqual(inCoverage(PARIS), false, 'Paris outside DACH coverage');
  assert.strictEqual(cleanLocation(OUT.Berlin), OUT.Berlin, 'cleanLocation accepts Berlin in DACH');
  assert.strictEqual(cleanLocation(OUT.Wien), OUT.Wien, 'cleanLocation accepts Wien in DACH');

  const [[w, s], [e, n]] = coverageBounds();
  const dach = mapLimits();
  assert.deepStrictEqual([w, s, e, n], [5.7, 45.6, 17.2, 55.1], 'DACH combined bounds');
  assert.ok(dach.maxBounds[0][0] < w, 'DACH maxBounds west margin');
  assert.ok(dach.maxBounds[0][1] < s, 'DACH maxBounds south margin');
  assert.ok(dach.maxBounds[1][0] > e, 'DACH maxBounds east margin');
  assert.ok(dach.maxBounds[1][1] > n, 'DACH maxBounds north margin');
  const widthPx = ((e - w) / 360) * 512 * 2 ** dach.minZoom;
  assert.ok(dach.minZoom < 6, 'DACH minZoom is lower than Swiss minZoom 6');
  assert.ok(widthPx <= 360 && widthPx > 180, 'DACH fits across phone width at minZoom');

  metaRegions({ regions: [] });
  assert.strictEqual(swissOnly(), true, 'empty meta resets back to Swiss-only');
  assert.strictEqual(mapLimits().minZoom, 6, 'reset restores Swiss minZoom 6');
}

console.log('map-dach: ok');
