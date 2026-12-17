// Merged 3D building tiles, bridges (decks & shapes), tunnel depth, x-ray geometry,
// compass, pinch-twist, and geo/geom2d tests.
// Replaces: test_building_tiles, test_bridge_decks, test_bridge_shapes, test_tunnel_depth,
// test_xray_geometry, test_compass, test_pinch_twist, test_geo.
import fs from 'node:fs';
import { createRequire } from 'node:module';
import {
  BUILDINGS_BASE, EmptyCells, FOOT, FOOT_POINTS, PART_BUILDINGS, behindEye, buildingKey,
  boxDistance, cell, cellAt, cellsAround, cellsUnder, datasetOf, datasetTilesets,
  dracoPrimitives, enuFrame, footGround, mercatorLngLat, mercatorMetres, nodeMatrix,
  parseB3dm, pickCells, tileBytes, tileMesh, toEcef, type B3dm, type DecodedMesh,
} from '../src/building-tiles.ts';
import {
  bridgeChains, clipToBox, decodeBridges, deckFloor, groupBridges, matchReal,
  memberDeck, nearestBridge, widthOf, type RealBridgeFile,
} from '../src/bridge-decks.ts';
import { archCurve, archRise, CABLE_LOW, cableZ, nodesOf, towerHeight, towersOf } from '../src/bridge-shapes.ts';
import { bridgeProfile, COVER, DEPTH, GRADE, RAMP, tunnelLine, tunnelProfile, tunnelSpot } from '../src/tunnel-depth.ts';
import { KIND, LINE_ORDER, MeshBuilder, sloped, stairTreads, tunnelPortals } from '../src/xray-geometry.ts';
import {
  CompassFilter, cameraNow, cameraReading, courseOf, onCompass,
  SPREAD_MIN, angDiff, compassOff, compassReading, swissDeclination,
} from '../src/compass.ts';
import { TWIST_DEG, ZOOM_LOCK, needDeg, turnDeg, twistStarts, type FingerVector, type Twist } from '../src/pinch-twist.ts';
import {
  bearingDeg, boxAround, cumKm, distKm, distM, kxAt, lengthKm, localFrame, M_PER_DEG,
  mercY, metresPerPixel, offset, pathBearing, pointAtKm, projectOnSeg, projectOnto,
  segAt, splitAtKm, stationFrame, tileKey, tileLat, tileLng, tileOf, tilesInBox,
} from '../src/geo.ts';
import { cumLength, inRing, lineDist, nearestOnLine, pointAtLength, segDist, SegmentGrid, segT, type XY } from '../src/geom2d.ts';
import { assert, eq, finish, group, near, test, testAsync } from './test-util.mts';

const close = (a: number | null | undefined, b: number, tol = 0.01) => a != null && Math.abs(a - b) <= tol;
const sameLL = (p: LngLat, q: LngLat) => p[0] === q[0] && p[1] === q[1];

// ======================================================================
// 1. Building tiles (src/building-tiles.ts)
// ======================================================================
group('Building tiles');
const TROOT = {
  asset: { version: '1.1' },
  root: {
    boundingVolume: {},
    children: [
      { content: { uri: '20261116/sb2_0/tileset.json' } },
      { content: { uri: '20261116/sb3_0/tileset.json' } },
      { content: { uri: 'elsewhere/sb9_9/tileset.json' } },
      {},
    ],
  },
};
const SB3 = {
  root: { boundingVolume: { region: [0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662, 186.5, 3705.0] } },
};
const SB2 = {
  root: { boundingVolume: { region: [0.1040118274090453, 0.8005554534866727, 0.1831240027021035, 0.8241716096914917, 277.6, 4563.2] } },
};

test('datasets, cells, overlap, camera culling, empty cells, pickCells, transforms, keys', () => {
  const found = datasetTilesets(TROOT), ds = datasetOf('sb3_0', found[1].url, SB3)!, sb2 = datasetOf('sb2_0', found[0].url, SB2)!;
  assert(found.length === 3 && found[1].name === 'sb3_0' && ds.level === 11 && ds.base === BUILDINGS_BASE + '20261116/sb3_0/');
  assert(datasetOf('sb9_9', found[2].url, SB3) === null && datasetOf('sb3_0', found[1].url, { root: {} }) === null);

  const hb: LngLat = [8.5402, 47.3782];
  eq(cellAt(ds, ...hb), [1329, 1610]);
  const c = cell(ds, 1329, 1610);
  assert(c.url === BUILDINGS_BASE + '20261116/sb3_0/11/1329/1610.b3dm' && c.key === 'sb3_0/1329/1610');
  assert(c.west <= hb[0] && hb[0] < c.east && c.south <= hb[1] && hb[1] < c.north);
  assert(close(c.west, 8.539571, 1e-6) && close(c.south, 47.377308, 1e-6) && close(c.east, 8.541147, 1e-6));
  assert(close(c.north, 47.378277, 1e-6) && close(c.size, 119, 1.5) && cellAt(ds, 5.9, 46) === null && cellAt(ds, 8.5, 48.5) === null);
  const around = cellsAround([ds], hb, 300);
  assert(around.some((x) => x.key === c.key) && around.every((x) => boxDistance(x, hb) <= 300));
  assert(around.length > 25 && around.length < 40 && new Set(around.map((x) => x.key)).size === around.length);
  assert(boxDistance(c, hb) === 0 && close(boxDistance(c, offset([c.east, hb[1]], 100, 0)), 100, 0.5));
  const [mx0, my0] = mercatorMetres(hb, [8.5512, 47.3701]), back = mercatorLngLat(hb, mx0, my0);
  near(back[0], 8.5512, 1e-9);
  near(back[1], 47.3701, 1e-9);

  const cite: LngLat = [6.6355, 46.5235], big = cell(sb2, ...cellAt(sb2, ...cite)!);
  assert(big.key === 'sb2_0/76/247' && big.level === 9 && close(big.size, 678, 10) && cellAt(ds, ...cite) !== null);
  const corner = offset([big.east, big.north], -20, -20);
  assert(distM(big.center, corner) > 300 && cellsAround([sb2], corner, 300).some((x) => x.key === big.key));
  assert(cellsAround([sb2], corner, 0).map((x) => x.key).join() === big.key);
  const mids = [new Float32Array([0, 0, 150, 60, -300, -100])], under = cellsUnder([ds, sb2], big, mids);
  assert(
    under.size === 3 &&
      [[0, 0], [150, 60], [-300, -100]].every(([x, y]) => under.has(`sb3_0/${cellAt(ds, ...mercatorLngLat(big.center, x, y))!.join('/')}`)),
  );
  assert(cellsUnder([ds, sb2], cell(ds, ...cellAt(ds, ...cite)!), mids).size === 0);

  const pitch = (60 * Math.PI) / 180, eye = [0, -800, 600] as const, look = [0, Math.sin(pitch), -Math.cos(pitch)] as const;
  assert(!behindEye(-60, -60, 60, 60, 0, eye, look) && behindEye(-60, -1400, 60, -1280, 0, eye, look));
  assert(!behindEye(-60, -1400, 60, -1280, -1000, eye, look) && !behindEye(-60, -900, 60, -700, 0, eye, look));
  assert(!behindEye(-60, -1400, 60, -1280, 0, eye, [0, 0, -1]));

  const e = new EmptyCells(3), urls = ['1/1', '1/2', '1/3', '1/4'].map((k) => ds.base + '11/' + k + '.b3dm');
  assert(e.add(urls[0]) && !e.add(urls[0]) && e.has(urls[0]));
  for (const u of urls.slice(1)) e.add(u);
  assert(e.size === 3 && !e.has(urls[0]) && e.has(urls[3]));
  const old = BUILDINGS_BASE + '20250101/sb3_0/11/9/9.b3dm', again = new EmptyCells();
  again.load([...e.list(), old], [ds, sb2]);
  assert(again.size === 3 && !again.has(old));

  const cells = [
    { key: 'near', size: 120, d: 300, on: true }, { key: 'far', size: 120, d: 5000, on: true },
    { key: 'behind', size: 120, d: 100, on: false }, { key: 'mid', size: 120, d: 900, on: true },
    { key: 'nearest', size: 120, d: 150, on: true },
  ];
  const picked = pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on }), { focalPx: 1000, minPx: 36, maxCells: 10 });
  assert(picked.map((x) => x.key).join() === 'nearest,near,mid' && picked[0].eyeDist === 150);
  assert(pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on }), { focalPx: 1000, minPx: 36, maxCells: 2 }).length === 2);
  const ranked = pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on, rank: -x.d }), { focalPx: 1000, minPx: 36, maxCells: 2 });
  assert(ranked.map((x) => x.key).join() === 'mid,near');

  const o: LngLat = [8.54, 47.378], p = offset(o, 100, 50), out = new Float64Array(3);
  enuFrame(o)(...toEcef(p[0], p[1], 10), out, 0);
  const [mx, my] = mercatorMetres(o, p);
  assert(close(out[0], 100, 0.3) && close(out[1], 50, 0.15) && close(out[2], 10, 0.01) && close(mx, out[0], 0.005) && close(my, out[1], 0.005));
  const m = nodeMatrix({ translation: [1, 2, 3], rotation: [0, 0, Math.SQRT1_2, Math.SQRT1_2], scale: [2, 2, 2] });
  const m2 = nodeMatrix({ matrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1] });
  assert(close(m[0] + m[12], 1, 1e-9) && close(m[1] + m[13], 4, 1e-9) && close(m[2] + m[14], 3, 1e-9) && m2[13] === 6);
  eq(
    [
      buildingKey('ID_213EE396-847F-4AFA-A409-111BA7555F59'), buildingKey('213ee396-847f-4afa'),
      buildingKey('ID_{213EE396-847F-4AFA-A409-111BA7555F59}'), buildingKey(undefined),
      buildingKey(''), buildingKey(42), buildingKey('ID_xyz'),
    ],
    [0x213EE396847F, 0x213EE396847F, 0x213EE396847F, 0, 0, 0, 0],
  );
});

test('synthetic building meshes, flat floor on slope, wallFeet rules', () => {
  type Box = { x: [number, number]; y: [number, number]; z: [number, number]; leave?: string };
  const buildMesh = (o: LngLat, boxes: Box[], more: number[][][] = [], batch: Record<string, unknown[]> = {}, doubleSided = false) => {
    const [rx, ry, rz] = toEcef(o[0], o[1], 400), positions: number[] = [], indices: number[] = [];
    const corner = ([x, y, z]: number[]) => {
      const [lng, lat] = mercatorLngLat(o, x, y), [X, Y, Z] = toEcef(lng, lat, 400 + z);
      positions.push(X - rx, Z - rz, -(Y - ry));
      return positions.length / 3 - 1;
    };
    const quad = (q: number[][]) => {
      const [a, b, c, d] = q.map(corner);
      indices.push(a, b, c, a, c, d);
      if (doubleSided) indices.push(a, c, b, a, d, c);
    };
    for (const { x: [x0, x1], y: [y0, y1], z: [z0, z1], leave = '' } of boxes) {
      const faces: Record<string, number[][]> = {
        b: [[x0, y0, z0], [x1, y0, z0], [x1, y1, z0], [x0, y1, z0]],
        t: [[x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]],
        w: [[x0, y0, z0], [x0, y1, z0], [x0, y1, z1], [x0, y0, z1]],
        e: [[x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [x1, y0, z1]],
        s: [[x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]],
        n: [[x0, y1, z0], [x1, y1, z0], [x1, y1, z1], [x0, y1, z1]],
      };
      for (const [f, q] of Object.entries(faces)) if (!leave.includes(f)) quad(q);
    }
    for (const q of more) quad(q);
    const decoded: DecodedMesh = {
      positions: new Float32Array(positions), indices: Uint32Array.from(indices), batchIds: new Float32Array(positions.length / 3),
    };
    const tile: B3dm = { rtc: [rx, ry, rz], batchLength: 1, batch, gltf: {}, bin: new Uint8Array() };
    return tileMesh(tile, [{ data: new Uint8Array(), position: 0, batchId: 0, matrix: nodeMatrix({}) }], [decoded], o);
  };

  const mesh = buildMesh([8.54, 47.378], [{ x: [-5, 5], y: [-5, 5], z: [0, 8] }], [], { GELAENDEPUNKT: [352], DACH_MAX: [360] }, true);
  const part = mesh.parts[0];
  assert(mesh.buildings === 1 && mesh.parts.length === 1 && mesh.triangles === 12 && part.positions.length / 4 === 8);
  const xs: number[] = [], zs: number[] = [], feet: boolean[] = [];
  for (let i = 0; i < part.positions.length; i += 4) {
    xs.push(part.positions[i]);
    zs.push(part.positions[i + 2]);
    feet.push(part.positions[i + 3] >= FOOT);
  }
  assert(Math.min(...xs) === -50 && Math.max(...xs) === 50 && Math.min(...zs) === 0 && Math.max(...zs) === 80);
  assert(feet.filter(Boolean).length === 4 && feet.every((f, k) => f === (zs[k] === 0)));
  assert(close(part.centers[0], 0) && close(part.centers[1], 0) && close(part.heights[0], 8) && close(mesh.top, 8));
  assert(part.lowest.length === FOOT_POINTS * 2 && part.indices.every((i) => i < 8));

  const slopePart = buildMesh([6.6355, 46.5235], [{ x: [202, 222], y: [206, 218], z: [0, 9] }]).parts[0];
  const floor = [[202, 206], [222, 206], [222, 218], [202, 218]], got = new Set<string>();
  for (let k = 0; k < FOOT_POINTS; k++) got.add(`${Math.round(slopePart.lowest[k * 2])},${Math.round(slopePart.lowest[k * 2 + 1])}`);
  assert(floor.every(([x, y]) => got.has(`${x},${y}`)));
  for (let a = 0; a < 16; a++) {
    const dx = Math.cos((a * Math.PI) / 8), dy = Math.sin((a * Math.PI) / 8);
    const g = (x: number, y: number) => 500 - 0.15 * (x * dx + y * dy);
    assert(footGround(slopePart.lowest, 0, g) - Math.min(...floor.map(([x, y]) => g(x, y))) < 0.01);
  }
  assert(footGround([1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2], 0, (x, y) => x * 10 + y) === 12);

  const feetOf = (boxes: Box[], kind?: string, more: number[][][] = [], batch: Record<string, unknown[]> = {}) => {
    const p = buildMesh([8.5476, 47.3763], boxes, more, kind ? { ...batch, OBJEKTART: [kind] } : batch).parts[0];
    const out: string[] = [];
    for (let i = 0; i < p.positions.length; i += 4) {
      if (p.positions[i + 3] >= FOOT) out.push([0, 1, 2].map((k) => Math.round(p.positions[i + k] / 10)).join(','));
    }
    return out.sort();
  };
  const ground = ['-10,-5,0', '-10,5,0', '0,-5,0', '0,5,0'];
  const block: Box = { x: [-10, 0], y: [-5, 5], z: [0, 20], leave: 'b' };
  const wing: Box = { x: [0, 10], y: [-4, 4], z: [12, 20], leave: 'w' };
  eq(feetOf([block, wing]), [...ground, '0,-4,12', '0,4,12', '10,-4,12', '10,4,12'].sort());
  eq(feetOf([block, wing], 'Flugdach'), ground);
  assert(feetOf([block, wing], 'Verbindungsbrücke').length === 4 && feetOf([block, wing], 'Verbindungsbruecke').length === 4);
  eq(feetOf([{ x: [0, 10], y: [-4, 4], z: [0, 8] }], undefined, [], { DACH_MAX: [520], GELAENDEPUNKT: [500] }).length, 0);
  eq(
    feetOf([{ x: [-10, 10], y: [-10, 10], z: [0, 20], leave: 'bt' }, { x: [-3, 3], y: [-3, 3], z: [5, 20], leave: 't' }], undefined, [
      [[-10, 3, 20], [10, 3, 20], [10, 10, 20], [-10, 10, 20]], [[-10, -10, 20], [10, -10, 20], [10, -3, 20], [-10, -3, 20]],
      [[-10, -3, 20], [-3, -3, 20], [-3, 3, 20], [-10, 3, 20]], [[3, -3, 20], [10, -3, 20], [10, 3, 20], [3, 3, 20]],
    ]),
    ['-10,-10,0', '-10,10,0', '10,-10,0', '10,10,0'],
  );
  eq(
    feetOf(
      [{ x: [-10, 0], y: [-5, 5], z: [0, 10], leave: 'bt' }, { x: [-10, 5], y: [-5, 5], z: [10, 20], leave: 'b' }],
      undefined,
      [[[0, -5, 10], [5, -5, 10], [5, 5, 10], [0, 5, 10]]],
    ),
    ground,
  );
  eq(feetOf([{ x: [-10, 0], y: [-5, 5], z: [0, 8], leave: 'bt' }, { x: [-11, 1], y: [-6, 6], z: [8, 8.3] }]), ground);
});

await testAsync('real swissBUILDINGS3D 3.0 b3dm cell decoded with Draco', async () => {
  const raw = fs.readFileSync(new URL('./fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm', import.meta.url));
  const tile = parseB3dm(raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer);
  assert(tile.batchLength === 3 && tile.rtc.every((v) => Math.abs(v) > 1e5));
  eq(tile.batch.OBJEKTART, ['Offenes Gebaeude', 'Gebaeude Einzelhaus', 'Gebaeude Einzelhaus']);
  const prims = dracoPrimitives(tile);
  assert(prims.length >= 1 && prims.every((p) => p.data.length > 0 && p.batchId !== undefined));
  const require = createRequire(import.meta.url);
  type Draco = {
    Decoder: new () => any; DecoderBuffer: new () => any; Mesh: new () => any;
    DT_FLOAT32: number; HEAPF32: Float32Array; HEAPU32: Uint32Array;
    _malloc(n: number): number; _free(p: number): void; destroy(o: unknown): void;
  };
  const d = await (require('draco3d') as { createDecoderModule(o: object): Promise<Draco> }).createDecoderModule({});
  const decoded = prims.map((p): DecodedMesh => {
    const dec = new d.Decoder(), buf = new d.DecoderBuffer(), m = new d.Mesh();
    buf.Init(new Int8Array(p.data.buffer, p.data.byteOffset, p.data.byteLength), p.data.byteLength);
    if (!dec.DecodeBufferToMesh(buf, m).ok()) throw new Error('Draco');
    const n = m.num_points(), f = m.num_faces();
    const attr = (id: number) => {
      const a = dec.GetAttributeByUniqueId(m, id), sz = n * a.num_components() * 4, ptr = d._malloc(sz);
      dec.GetAttributeDataArrayForAllPoints(m, a, d.DT_FLOAT32, sz, ptr);
      const o = new Float32Array(d.HEAPF32.buffer, ptr, sz / 4).slice();
      d._free(ptr);
      return o;
    };
    const ptr = d._malloc(f * 12);
    dec.GetTrianglesUInt32Array(m, f * 12, ptr);
    const indices = new Uint32Array(d.HEAPU32.buffer, ptr, f * 3).slice();
    d._free(ptr);
    const res = { positions: attr(p.position), indices, batchIds: attr(p.batchId!) };
    d.destroy(m);
    d.destroy(buf);
    d.destroy(dec);
    return res;
  });

  const sb3 = datasetOf('sb3_0', datasetTilesets(TROOT)[1].url, SB3)!;
  const mesh = tileMesh(tile, prims, decoded, cell(sb3, 1320, 1630).center), part = mesh.parts[0];
  const srcTris = decoded.reduce((n, m) => n + m.indices.length / 3, 0);
  const srcPts = decoded.reduce((n, m) => n + m.positions.length / 3, 0);
  assert(mesh.buildings === 3 && mesh.parts.length === 1 && part.centers.length === 6);
  assert(mesh.triangles > 0 && mesh.triangles <= srcTris && part.positions.length / 4 < srcPts / 2);

  let inside = true, low = Infinity, feet = 0;
  for (let i = 0; i < part.positions.length; i += 4) {
    if (Math.abs(part.positions[i]) > 900 || Math.abs(part.positions[i + 1]) > 900) inside = false;
    low = Math.min(low, part.positions[i + 2]);
    if (part.positions[i + 3] >= FOOT) feet++;
  }
  const ids = tile.batch['gml:id'] as string[];
  assert(inside && low >= -5 && feet > 0 && part.keys.length === 3 && [...part.keys].every((k, b) => k > 0 && k === buildingKey(ids[b])));
  assert(close(part.heights[1], 24.16, 0.1) && close(part.heights[2], 20.53, 0.1) && close(part.heights[0], 5.87, 0.15));
  for (const b of [1, 2]) {
    const foot: [number, number][] = [];
    for (let i = 0; i < part.positions.length; i += 4) {
      if (part.positions[i + 3] === b + FOOT && part.positions[i + 2] === 0) foot.push([part.positions[i] / 10, part.positions[i + 1] / 10]);
    }
    const pts = Array.from({ length: FOOT_POINTS }, (_, k) => [
      part.lowest[(b * FOOT_POINTS + k) * 2], part.lowest[(b * FOOT_POINTS + k) * 2 + 1],
    ]);
    assert(pts.every(([x, y]) => foot.some(([fx, fy]) => Math.abs(fx - x) <= 0.051 && Math.abs(fy - y) <= 0.051)));
    for (let a = 0; a < 8; a++) {
      const dx = Math.cos((a * Math.PI) / 4), dy = Math.sin((a * Math.PI) / 4);
      const g = (x: number, y: number) => -0.2 * (x * dx + y * dy);
      assert(footGround(part.lowest, b, g) - Math.min(...foot.map(([x, y]) => g(x, y))) < 0.05);
    }
  }
  assert(part.indices.every((i) => i < part.positions.length / 4) && tileBytes(mesh) === part.positions.byteLength + part.indices.byteLength);
  assert(tileBytes(mesh) < raw.length * 4 && PART_BUILDINGS % 4 === 0 && FOOT > PART_BUILDINGS);
});

// ======================================================================
// 2. Bridges (decks & shapes), Tunnel depth, X-ray geometry
// ======================================================================
group('Bridges, tunnels & x-ray geometry');
test('bridge-decks: chains, ends, switches, nearestBridge, real bridges, grouping, memberDeck, deckFloor, clipToBox', () => {
  const ky = 1 / M_PER_DEG, kx = 1 / kxAt(46), A: LngLat = [7, 46], M: LngLat = [7.001, 46], B: LngLat = [7.002, 46];
  const cut = [{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [B, M] }];
  const [b] = bridgeChains(cut, [], () => false);
  const endsOk = (sameLL(b.pts[0], A) && sameLL(b.pts[2], B)) || (sameLL(b.pts[0], B) && sameLL(b.pts[2], A));
  assert(b.pts.length === 3 && endsOk && close(b.along[2], distM(A, B)) && close(b.along[1], distM(A, M)));
  assert(b.along[0] === 0 && b.box.join() === '7,46,7.002,46' && b.cls === 'rail' && b.solidA && b.solidB);
  assert(bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [[M[0] + 0.5 * kx, 46], B] }], [], () => false).length === 1);
  assert(bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [[M[0] + 2 * kx, 46], B] }], [], () => false).length === 2);
  const twice = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [M, A] }], [], () => false);
  assert(twice.length === 1 && twice[0].pts.length === 2 && twice[0].solidA && twice[0].solidB);
  assert(bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'minor', pts: [A, M] }], [], () => false).length === 2);

  const [bt] = bridgeChains(cut, [[B[0], B[1] + 2 * ky]], () => false);
  const [bt5] = bridgeChains(cut, [[B[0], B[1] + 5 * ky]], () => false);
  const [bd] = bridgeChains(cut, [], (p) => p[0] === 7);
  assert(!(sameLL(bt.pts[0], B) ? bt.solidA : bt.solidB) && (sameLL(bt.pts[0], A) ? bt.solidA : bt.solidB) && bt5.solidA && bt5.solidB);
  assert(!(sameLL(bd.pts[0], A) ? bd.solidA : bd.solidB) && (sameLL(bd.pts[0], B) ? bd.solidA : bd.solidB));

  const three = [{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [M, B] }, { cls: 'rail', pts: [M, [7.001, 46.001] as LngLat] }];
  const ts = bridgeChains(three, [], () => false);
  assert(ts.length === 2 && close(ts.reduce((s, x) => s + x.along.at(-1)!, 0), three.reduce((s, x) => s + distM(x.pts[0], x.pts[1]), 0)));
  const branch = ts.find((x) => x.pts.length === 2 && (sameLL(x.pts[0], M) || sameLL(x.pts[1], M)))!;
  assert(sameLL(branch.pts[0], M) ? !branch.solidA && branch.solidB : !branch.solidB && branch.solidA);
  const other = bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'minor', pts: [M, B] }], [], () => false);
  assert(other.length === 2 && other.every((x) => (sameLL(x.pts[0], M) ? !x.solidA : !x.solidB)));
  const P: LngLat = [M[0] + 0.6 * kx, M[1]];
  assert(sameLL(bridgeChains([{ cls: 'rail', pts: [A, M] }, { cls: 'rail', pts: [P, M] }], [], () => false)[0].pts.at(-1)!, P));
  assert(bridgeChains([{ cls: 'rail', pts: [A, A, M] }], [], () => false)[0].pts.length === 2);

  const ns = bridgeChains([{ cls: 'rail', pts: [[7.0015, 45.999], [7.0015, 46.0005]] }], [], () => false);
  const ew = bridgeChains(cut, [], () => false), all = [...ns, ...ew], ewb = ew[0], fromA = sameLL(ewb.pts[0], A);
  const p: LngLat = [7.0005, 46 + 3 * ky], east = (q: LngLat): LngLat => [q[0] + 10 * kx, q[1]];
  const hit = nearestBridge(all, p, p, east(p));
  assert(hit?.bridge === ewb && close(hit.s, fromA ? distM(A, [7.0005, 46]) : distM(A, B) - distM(A, [7.0005, 46]), 0.1));
  assert(nearestBridge(all, p, p, [p[0], p[1] + 10 * ky]) === null && nearestBridge(all, p, p, p)?.bridge === ewb);
  const off: LngLat = [7.0005, 46 + 10 * ky];
  assert(nearestBridge(all, off, off, east(off)) === null && nearestBridge(all, off, off, east(off), 12)?.bridge === ewb);
  const pastB: LngLat = [B[0] + 5 * kx, 46], beforeA: LngLat = [A[0] - 5 * kx, 46], onNs: LngLat = [7.0015 + 2 * kx, 45.9995];
  assert(close(nearestBridge(all, pastB, pastB, east(pastB))?.s, fromA ? distM(A, B) : 0));
  assert(close(nearestBridge(all, beforeA, beforeA, east(beforeA))?.s, fromA ? 0 : distM(A, B)));
  assert(nearestBridge(all, onNs, onNs, [onNs[0], onNs[1] - 10 * ky])?.bridge === ns[0]);

  const enc = (pts: [number, number, number][]) => {
    const q = pts.map(([x, y, h]) => [Math.round(x * 1e6), Math.round(y * 1e6), Math.round(h * 10)]);
    return q.flatMap((v, k) => (k ? v.map((c, j) => c - q[k - 1][j]) : v));
  };
  const R = 200;
  const arc = (n: number) => Array.from({ length: n + 1 }, (_, k) => {
    const t = ((k / n) * Math.PI) / 2;
    return [7 + R * Math.cos(t) * kx, 46 + R * Math.sin(t) * ky, 600 + (10 * k) / n] as [number, number, number];
  });
  const reals = decodeBridges({
    bridges: [
      { i: 1, c: 'rail', s: 'arch', p: enc(arc(24)) },
      { i: 2, c: 'road', s: 'beam', p: enc([[7.01, 46 + 12 * ky, 500], [7.01 + 100 * kx, 46 + 12 * ky, 504]]) },
      { i: 3, c: 'other', p: enc([[7.02, 46, 1]]) },
    ],
  } as RealBridgeFile);
  assert(reals.length === 2 && reals[0].i === 1 && reals[0].s === 'arch' && reals[1].s === 'beam');
  assert(close(reals[0].along[24], (Math.PI / 2) * R, 0.5) && close(reals[0].h[24], 610));

  const chain = (pts: LngLat[], cls = 'minor') => bridgeChains([{ cls, pts }], [], () => false)[0];
  const curved = chain(arc(5).reverse().map(([x, y]) => [x, y]), 'rail');
  matchReal(curved, reals);
  assert(curved.real && close(curved.real[0], 610, 0.05) && close(curved.real[5], 600, 0.05) && curved.structure === 'arch');

  const onRoad = (cls: string) => chain([[7.01, 46 + 12 * ky], [7.01 + 50 * kx, 46 + 12 * ky], [7.01 + 100 * kx, 46 + 12 * ky]], cls);
  const rOn = onRoad('rail'), tOn = onRoad('transit'), rdOn = chain(arc(5).map(([x, y]) => [x, y]), 'minor');
  const beside = chain([[7.01, 46], [7.01 + 50 * kx, 46], [7.01 + 100 * kx, 46]]);
  const closeB = chain([[7.01, 46 + 9 * ky], [7.01 + 50 * kx, 46 + 9 * ky], [7.01 + 100 * kx, 46 + 9 * ky]]);
  const across = chain([[7.01 + 50 * kx, 46 - 50 * ky], [7.01 + 50 * kx, 46 + 12 * ky], [7.01 + 50 * kx, 46 + 60 * ky]]);
  const part = chain([0, 25, 50, 100, 140].map((m) => [7.01 + m * kx, 46 + 12 * ky] as LngLat));
  const half = chain([0, 50, 100, 140, 180, 220].map((m) => [7.01 + m * kx, 46 + 12 * ky] as LngLat));
  const gap = chain([0, 25, 50, 75, 100].map((m, k) => [7.01 + m * kx, 46 + (k === 2 ? 30 : 12) * ky] as LngLat));
  for (const x of [rOn, tOn, rdOn, beside, closeB, across, part, half, gap]) matchReal(x, reals);
  assert(rOn.real === null && !!tOn.real && rdOn.real === null && beside.real === null && across.real === null && half.real === null);
  assert(closeB.real && close(closeB.real[1], 502) && closeB.structure === 'beam');
  const ph = part.real && (sameLL(part.pts[0], [7.01, 46 + 12 * ky]) ? [...part.real] : [...part.real].reverse());
  const gh = gap.real && (sameLL(gap.pts[0], [7.01, 46 + 12 * ky]) ? [...gap.real] : [...gap.real].reverse());
  assert(ph && close(ph[0], 500) && close(ph[3], 504) && close(ph[4], 504) && gh && close(gh[2], 502, 0.1));
  const kept = closeB.real;
  matchReal(closeB, reals);
  assert(closeB.real === kept);
  matchReal(curved, []);
  assert(curved.real === null);

  const line = (cls: string, ...xy: [number, number][]) =>
    bridgeChains([{ cls, pts: xy.map(([x, y]): LngLat => [7 + x * kx, 46 + y * ky]) }], [], () => false)[0];
  eq([widthOf('rail'), widthOf('transit'), widthOf('secondary'), widthOf('footway')], [5, 4, 7, 3.4]);

  const e1 = line('secondary', [0, 0], [100, 0], [200, 0]), w1 = line('secondary', [20, 9], [170, 9]);
  groupBridges([e1, w1]);
  assert(e1.group && e1.group === w1.group && e1.group.spine === e1 && close(w1.widen, 1, 0.05));
  assert(close(w1.spineS?.[0], 20, 0.1) && close(w1.spineS?.[1], 170, 0.1));
  groupBridges([e1]);
  assert(!e1.group && e1.widen === undefined && e1.spineS === undefined);

  const rl = line('rail', [0, 0], [200, 0]), rd = line('secondary', [0, 20], [200, 20]), cr = line('secondary', [100, -100], [100, 100]);
  groupBridges([rl, rd]);
  assert(!rl.group && !rd.group);
  groupBridges([rl, cr]);
  assert(!rl.group && !cr.group);

  const gA = line('secondary', [0, 0], [200, 0]), gB = line('secondary', [0, 9], [200, 9]);
  gA.real = new Float64Array(2).fill(500);
  gB.real = new Float64Array(2).fill(505);
  groupBridges([gA, gB]);
  assert(!gA.group);
  gB.real = new Float64Array(2).fill(501);
  groupBridges([gA, gB]);
  assert(gA.group === gB.group);

  const mn = line('secondary', [0, 0], [150, 0], [300, 0]), sl = line('secondary', [0, 9], [60, 9], [120, 9], [200, 60]);
  groupBridges([mn, sl]);
  assert(sl.group?.spine === mn && close(sl.spineS?.[2], 120, 0.1) && Number.isNaN(sl.spineS?.[3]));

  const mn2 = line('secondary', [0, 0], [300, 0]), sh = line('secondary', [0, 9], [100, 9], [110, 80]);
  groupBridges([mn2, sh]);
  assert(close(sh.spineS?.[1], 100, 0.1) && Number.isNaN(sh.spineS?.[2]));

  const ms = line('secondary', [0, 0], [200, 0]), lg = line('footway', [0, 6], [205, 6]);
  ms.real = new Float64Array(2).fill(500);
  groupBridges([ms, lg]);
  assert(ms.group?.spine === ms);

  const r2 = line('secondary', [0, 0], [200, 0]), tr2 = line('transit', [0, 6.5], [180, 6.5]), ft2 = line('footway', [10, 11.2], [190, 11.2]);
  r2.structure = 'arch';
  tr2.structure = 'arch';
  ft2.structure = 'beam';
  groupBridges([ft2, r2, tr2]);
  assert(r2.group === tr2.group && r2.group === ft2.group && r2.group!.structure === 'arch');
  assert(close(ft2.spineS?.[0], 10, 0.1) && close(r2.widen, 0.5, 0.05));
  groupBridges([]);
  groupBridges([r2]);
  assert(!r2.group);

  const own = () => 0, sp = (s: number) => s;
  const md1 = memberDeck([0, 50, 100], Float64Array.of(100, 50, 0), own, sp);
  assert(close(md1(10), 90) && close(md1(100), 0));
  const md2 = memberDeck([0, 50, 100], Float64Array.of(0, 50, NaN), own, () => 10);
  assert(close(md2(20), 10) && close(md2(45), 5) && close(md2(50), 0));
  assert(memberDeck([0, 50], Float64Array.of(NaN, NaN), own, sp) === own);
  const md3 = memberDeck([0, 50, 100], Float64Array.of(NaN, 50, 100), own, () => 10);
  assert(close(md3(-5), 0) && close(md3(55), 5) && close(md3(120), 10));

  const fl = deckFloor([0, 5, 10, 15], [100, 0, 110, 0], 0.5);
  assert([0, 2.5, 5, 10, 15].every((s) => Number.isFinite(fl(s))) && close(fl(0), 100.5) && close(fl(5), 105.5) && close(fl(15), 110.5));
  assert(deckFloor([0, 10], [0, 0], 0.5)(5) === -Infinity);
  eq(clipToBox([[-1, 0.5], [2, 0.5]], [0, 0, 1, 1]), [[[0, 0.5], [1, 0.5]]]);
  eq(clipToBox([[0.5, 0.5], [2, 0.5], [2, 0.7], [0.5, 0.7]], [0, 0, 1, 1]), [[[0.5, 0.5], [1, 0.5]], [[1, 0.7], [0.5, 0.7]]]);
  eq(clipToBox([[2, 2], [3, 3]], [0, 0, 1, 1]), []);
  const gClip = clipToBox([[6.99, 46.005], [7.005, 46.005], [7.005, 46.02]], [7, 46, 7.01, 46.01]);
  assert(gClip.length === 1 && sameLL(gClip[0][0], [7, 46.005]) && close(gClip[0][2][1], 46.01, 1e-12));
  eq(clipToBox([[100, 100], [200, 100]], [0, 0, 4096, 4096]), [[[100, 100], [200, 100]]]);
});

test('bridge-shapes, tunnel-depth, and xray-geometry', () => {
  const nd = nodesOf([0, 136], 20);
  assert(nd.length === 8 && nd[0] === 0 && nd[7] === 136 && nd.every((s, i) => !i || close(s - nd[i - 1], 136 / 7, 1e-9)));
  assert(nodesOf([0, 15], 20, 2).length === 3 && nodesOf([], 10).length === 0);
  const nt = nodesOf([0, 20, 80, 100], 10);
  assert(nt.includes(20) && nt.includes(80) && nt.length === 11);
  eq([archRise(16, 30), archRise(16, 5), archRise(16, 3), archRise(6, 1.5), archRise(0, 10)], [8, 5, null, null, null]);

  const half = archCurve(16, 8, 8), flat = archCurve(20, 4, 8), rad = (100 + 16) / 8;
  assert(half.length === 9 && close(half[4][0], 8, 1e-9) && close(half[4][1], 8, 1e-9));
  assert(half.every(([u, z]) => close(Math.hypot(u - 8, z), 8, 1e-9)) && half.every(([u], i) => !i || u > half[i - 1][0]));
  assert(close(flat[4][1], 4, 1e-9) && flat.every(([u, z]) => close(Math.hypot(u - 10, z - (4 - rad)), rad, 1e-9) && z >= -1e-9 && z <= 4 + 1e-9));
  eq([towersOf('suspension', 200), towersOf('cable-stayed', 100), towersOf('cable-stayed', 400)], [[40, 160], [50], [100, 300]]);
  const ts = towersOf('suspension', 200), top = towerHeight('suspension', 200, ts);
  assert(close(top, 120 / 8 + CABLE_LOW, 1e-9) && close(cableZ(40, 200, ts, top), top, 1e-9));
  assert(close(cableZ(100, 200, ts, top), CABLE_LOW, 1e-9) && close(cableZ(0, 200, ts, top), 0, 1e-9));
  assert(cableZ(70, 200, ts, top) < cableZ(50, 200, ts, top) && cableZ(20, 200, ts, top) < top / 2);
  assert(close(towerHeight('cable-stayed', 100, [50]), 20, 1e-9) && towerHeight('cable-stayed', 20, [10]) === 6);

  const prof = (len: number, g: (s: number) => number | null, a = true, b = true) => {
    const al: number[] = [], gr: (number | null)[] = [];
    for (let s = 0; s <= len; s += 50) {
      al.push(s);
      gr.push(g(s));
    }
    return { al, gr, h: tunnelProfile(al, gr, a, b) };
  };
  const c1 = prof(2000, () => 500).h;
  assert(close(c1(0, 500), 500) && close(c1(RAMP / 2, 500), 500 - DEPTH / 2));
  assert(close(c1(1000, 500), 500 - DEPTH) && close(c1(30, 500), 500 - (DEPTH * 30) / RAMP));
  const mg = (s: number) => 1200 + (20 * s) / 14000 + 1700 * Math.sin((Math.PI * s) / 14000), mt = prof(14000, mg);
  assert(mt.h(7000, mg(7000))! > 1150 && mt.h(7000, mg(7000))! < 1225 && mt.al.every((s, i) => mt.h(s, mt.gr[i])! <= mt.gr[i]! + 1e-6));
  const cutM = tunnelProfile(mt.al.slice(0, 141), mt.gr.slice(0, 141), true, false)(7000, mg(7000))!;
  assert(cutM < 1200 + GRADE * 7000 + 1 && cutM < mg(7000) - 1000);
  assert(prof(2000, (s) => (s > 800 && s < 1200 ? 470 : 500)).h(1000, 470)! <= 470 - COVER);
  const oz = prof(1500, (s) => 520 - s / 100, false, false).h(750, 512.5)!;
  assert(oz < 512.5 - DEPTH + 1e-6 && oz > 505 - DEPTH - 1 && tunnelProfile([0, 100], [null, 0], true, true)(50, null) === null);
  assert(close(tunnelProfile([0, 100, 1000], [500, 480, 500], true, true)(0, 500), 500));

  const al57: number[] = [], gr57: number[] = [];
  for (let s = 0; s <= 57000; s += 40) {
    al57.push(s);
    gr57.push(600 + 2000 * Math.sin((Math.PI * s) / 57000));
  }
  const t0 = performance.now(), h57 = tunnelProfile(al57, gr57, true, true);
  assert(al57.every((s, i) => h57(s, gr57[i])! <= 600 + 1e-6) && performance.now() - t0 < 200);

  const pts: LngLat[] = [[7, 46], [7.001, 46], [7.002, 46], [7.003, 46], [7.004, 46]], cum = [0, 0.077, 0.154, 0.231, 0.308];
  const sp1 = tunnelSpot(pts, cum, Uint8Array.from([0, 1, 1, 1, 0]), 0.154)!;
  assert(sp1.from === 0 && sp1.to === 4 && sp1.mouthA && sp1.mouthB && tunnelSpot(pts, cum, Uint8Array.from([0, 1, 1, 1, 0]), 0) === null);
  const sp2 = tunnelSpot(pts, cum, Uint8Array.from([1, 1, 1, 0, 0]), 0.1)!;
  assert(sp2.from === 0 && !sp2.mouthA && sp2.mouthB && sp2.to === 3);

  const bp = bridgeProfile(200, 500, 520, true, true)!;
  const bt1 = bridgeProfile(140, 1054.1, 1059.8, true, false)!, bt2 = bridgeProfile(140, 1060, 1050, false, false)!;
  assert(close(bp(100), 510) && close(bt1(140), 1054.1) && close(bt2(0), 1050) && bridgeProfile(140, null, 0, true, true) === null);
  const deck = bridgeProfile(200, 500, 560, true, false)!(200);
  for (const gz of [460, 560]) {
    const { al, gr } = prof(2000, () => gz), h = tunnelProfile(al, gr, true, true, deck, null);
    assert(close(h(0, gz), deck) && close(h(1000, gz), Math.min(deck + (gz - deck) * 0.5, gz) - DEPTH) && h(1000, gz)! <= gz - COVER);
    for (let s = 1; s <= 20; s++) assert(Math.abs(h(s, gz)! - h(s - 1, gz)!) < 0.5);
  }
  const pts6: LngLat[] = [...pts, [7.005, 46]], cum6 = [...cum, 0.385], lvl6 = Uint8Array.from([0, 2, 2, 1, 1, 0]);
  assert(tunnelSpot(pts6, cum6, lvl6, 0.077)?.bridge && tunnelSpot(pts6, cum6, lvl6, 0.308)?.from === 2);
  assert(tunnelSpot(pts6, cum6, lvl6, 0.35)?.to === 5 && tunnelSpot(pts6, cum6, Uint8Array.from([0, 2, 2, 0, 0, 0]), 0.2)?.bridge);
  assert(tunnelSpot(pts6, cum6, lvl6, 0.04)?.bridge);

  const vAl = [0, 100, 200, 300, 400, 500, 600], vGr = [980, 1150, 1150, 1150, 1150, 1150, 1150];
  const vh = tunnelProfile(vAl, vGr, true, false, 1054);
  const vOut = tunnelProfile([...vAl].reverse().map((s) => 600 - s), [...vGr].reverse(), false, true, null, 1054);
  assert([50, 150, 300].every((s) => vh(s, 1150)! > 1054 - DEPTH - GRADE * s - 1e-6) && close(vOut(600, 980), 1054) && vOut(550, 1150)! > 1054 - DEPTH - 1);
  assert(tunnelSpot(pts6, [0, 0.005, 0.01, 0.015, 0.015, 0.025], Uint8Array.from([0, 1, 1, 2, 2, 0]), 0.015, 3)?.bridge === true);

  const shH = tunnelProfile([0, 100, 200], [460, 460, 460], true, true, 500, 490);
  assert(close(shH(0, 460), 500) && close(shH(200, 460), 490));
  for (let s = 0.5; s <= 200; s += 0.5) assert(Math.abs(shH(s, 460)! - shH(s - 0.5, 460)!) < 0.5);
  const tl = tunnelLine([[7, 46], [7.02, 46]], false, false, () => 500, 50);
  assert(tl.pts.length === Math.floor(distM([7, 46], [7.02, 46]) / 50) + 2 && close(tl.z[0], 500));
  assert(tl.z.every((v) => v != null && v <= 500 && v >= 500 - DEPTH - 1e-6));
  const hump = tunnelLine([[7, 46], [7.02, 46]], false, false, (p) => 500 + 800 * Math.sin((Math.PI * (p[0] - 7)) / 0.02), 50);
  assert(hump.z.every((v) => v != null && v <= 500 + 1e-6));

  const mb = new MeshBuilder();
  mb.path([[0, 0, 0], [10, 0, 0], [10, 10, -4]], false, KIND.walkArrow);
  mb.path([[0, 0, 0], [10, 0, 0], [10, 10, -4], [0, 10, -4]], false, KIND.walk);
  mb.path([[0, 0, 0], [10, 0, 0], [10, 10, -4], [0, 10, -4]], false, KIND.walkCasing);
  mb.path([[5, 5, 2], [5, 5, 2]], false, KIND.walkTread);
  const mesh = mb.build(), n = mesh.lines.length / 13, ks = [...Array(n)].map((_, i) => mesh.lines[i * 13 + 12]);
  assert(n === 8 && ks.every((k, i) => !i || LINE_ORDER.indexOf(k as never) >= LINE_ORDER.indexOf(ks[i - 1] as never)));
  assert(mesh.box.join() === '0,0,-4,10,10,0' && new MeshBuilder().build().lines.length === 0);
  const portals = tunnelPortals(
    [[[0, 0], [500, 0]], [[499, 0], [1000, 0]], [[0, 100], [30, 100]], [[0, 300], [400, 300]]],
    (q) => !(q[1] === 300 && q[0] > 300),
  );
  assert(portals.length === 3 && tunnelPortals([[[0, 0], [120, 0]]], undefined, 150).length === 0);
  assert(tunnelPortals([[[0, 0], [200, 0]]], undefined, 150).length === 2);
  const sPts = sloped([[0, 0], [19.5, 0], [20.5, 0], [40, 0]], [0, 0, -5, -5]);
  const sAt = (x: number) => {
    for (let i = 1; i < sPts.length; i++) {
      if (sPts[i][0] >= x) {
        const f = (x - sPts[i - 1][0]) / (sPts[i][0] - sPts[i - 1][0] || 1);
        return sPts[i - 1][2] + (sPts[i][2] - sPts[i - 1][2]) * f;
      }
    }
    return sPts.at(-1)![2];
  };
  const treads = stairTreads(sPts);
  assert(close(sAt(20), -2.5, 1e-6) && sAt(15.8) === 0 && sAt(24.2) === -5);
  assert(treads.length === 6 && treads.every((t) => close(t[3], 1, 1e-9) && close(t[4], 0, 1e-9)));
  const lift = sloped([[0, 0], [10, 0], [10, 0], [20, 0]], [0, 0, -8, -8], (i) => i === 2);
  assert(stairTreads(lift).length === 0 && lift.filter((p, i) => i && p[0] === lift[i - 1][0] && p[2] !== lift[i - 1][2]).length === 1);
  const endS = sloped([[0, 0], [40, 0], [40.02, 0]], [-4, -4, 0]);
  assert(endS.at(-1)![2] === 0 && close(endS.find((p, i) => i && p[2] === -4 && endS[i + 1]?.[2] > -4)![0], 40.02 - 6.6, 0.01));
});

// ======================================================================
// 3. Compass, pinch-twist, geo & geom2d
// ======================================================================
group('Compass, pinch-twist & geo/geom2d');
test('compass: W3C/iOS orientation, filter beam, declination, camera, GPS course, live listener', () => {
  const aNear = (a: number | null | undefined, b: number, tol = 0.5) => a != null && Math.abs(angDiff(a, b)) <= tol;
  const w3c = (alpha: number, beta: number, gamma: number, absolute = true) => ({ alpha, beta, gamma, absolute });
  for (const [e, rot, want, tol] of [
    [w3c(0, 0, 0), 0, 0, 0.5], [w3c(90, 0, 0), 0, 270, 0.5], [w3c(300, 0, 0), 0, 60, 0.5], [w3c(0, 45, 0), 0, 0, 0.5],
    [w3c(0, 90, 0), 0, 0, 0.5], [w3c(0, 120, 0), 0, 0, 0.5], [w3c(0, 0, 0), 90, 90, 0.5], [w3c(0, 0, 0), 270, 270, 0.5],
    [w3c(0, -10, 0), 0, 0, 0.5], [w3c(0, -90, 0), 0, 180, 0.5], [w3c(0, 0, 90), 270, 270, 0.5], [w3c(0, 0, 30), 0, 0, 5],
    [w3c(0, 35, 20), 0, 0, 8],
  ] as const) assert(aNear(compassReading(e, rot)?.deg, want, tol));
  for (const e of [w3c(0, 180, 0), w3c(0, -55, 0), w3c(0, 0, 0, false), { alpha: 0, beta: 0, gamma: 0 }, { alpha: null, beta: null, gamma: null }]) {
    assert(compassReading(e) == null);
  }
  let prev: number | null = null;
  for (let b = -180; b <= 180; b++) {
    const r = compassReading(w3c(30, b, 0));
    if (r && prev != null) assert(Math.abs(angDiff(r.deg, prev)) <= 5);
    prev = r ? r.deg : null;
  }
  assert(aNear(compassReading(w3c(0, -65, 0))?.deg, compassReading(w3c(0, -67, 0))!.deg, 2));
  const ios = (h: number, acc: number) => ({ alpha: 10, beta: 0, gamma: 0, webkitCompassHeading: h, webkitCompassAccuracy: acc });
  assert(aNear(compassReading(ios(100, 15))?.deg, 100) && compassReading(ios(100, 15))!.acc === 15);
  assert(aNear(compassReading(ios(300, 15), 90)?.deg, 30) && compassReading(ios(0, -1)) == null && compassOff(ios(0, -1)));

  const runF = (rs: [number, number | null][]) => {
    const f = new CompassFilter();
    rs.forEach(([deg, acc], i) => f.update({ deg, acc }, i * 50));
    return f;
  };
  const steadyF = runF(Array.from({ length: 200 }, () => [80, 8]));
  assert(aNear(steadyF.deg, 80) && Math.abs(steadyF.spread - SPREAD_MIN) < 0.5);
  assert(Math.abs(runF(Array.from({ length: 200 }, () => [80, 45])).spread - 45) < 1 && runF(Array.from({ length: 200 }, () => [80, null])).spread > 20);
  assert(runF(Array.from({ length: 200 }, (_, i) => [80 + (i % 2 ? 35 : -35), 8])).spread > 40);
  assert(aNear(runF(Array.from({ length: 60 }, (_, i) => [i < 20 ? 350 : 10, 8])).deg, 10, 1) && aNear(runF([[350, 8], [10, 8]]).deg, 355));
  const fp = runF([[0, 8], [0, 8]]);
  fp.update({ deg: 180, acc: 8 }, 10000);
  assert(aNear(fp.deg, 180));

  const at26 = Date.UTC(2026, 10, 25);
  assert(close(swissDeclination(7.44, at26), 3.39, 0.1) && close(swissDeclination(6.14, at26), 3.08, 0.1));
  assert(close(swissDeclination(9.37, at26), 3.85, 0.1) && close(swissDeclination(7.44, Date.UTC(2029, 0, 1)), 3.66, 0.1));
  const cam = (a: number, b: number, g: number) => cameraReading({ alpha: a, beta: b, gamma: g, absolute: true });
  assert(aNear(cam(0, 90, 0)?.deg, 0) && aNear(cam(270, 90, 0)?.deg, 90) && cam(0, 0, 0) == null);
  assert(cameraReading({ alpha: 10, beta: 90, gamma: 0, absolute: false }) == null);
  assert(aNear(cam(0, 25, 0)?.deg, 0) && cam(0, 25, 0)!.up! < -0.85 && Math.abs(angDiff(compassReading(w3c(0, 35, 20))!.deg, cam(0, 35, 20)!.deg)) > 10);
  const cIos = (b: number, acc: number) => cameraReading({ alpha: 0, beta: b, gamma: 0, webkitCompassHeading: 100, webkitCompassAccuracy: acc }, 90);
  assert(aNear(cIos(80, 15)?.deg, 190) && cIos(10, 15)!.acc === 60 && cIos(80, -1) == null);

  const east = (m: number): LngLat => [7.44 + m / (111320 * Math.cos((46.95 * Math.PI) / 180)), 46.95];
  const north = (m: number): LngLat => [7.44, 46.95 + m / 110540];
  const need = { withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1 };
  const fix = (ll: LngLat, acc: number, t: number, course: number | null = null, speed: number | null = null) => ({ ll, acc, t, course, speed });
  const walk = [fix(north(0), 5, 0), fix(north(6), 5, 4000)];
  assert(courseOf(walk, need) == null && aNear(courseOf([...walk, fix(north(14), 5, 9000)], need)?.deg, 0));
  assert(aNear(courseOf([...walk, fix(north(14), 5, 11000, 270, 1.3)], need)?.deg, 270) && aNear(courseOf([fix(north(0), 80, 0, 90, 20)], need)?.deg, 90));
  assert(courseOf([fix(east(0), 40, 0), fix(east(50), 40, 5000)], need) == null && courseOf([fix(east(0), 5, 0), fix(east(20), 5, 60000)], need) == null);
  assert(aNear(courseOf([fix(east(0), 80, 0, null, 0), fix(east(0), 5, 2000), fix(east(15), 5, 12000)], need)?.deg, 90));
  assert(aNear(courseOf([fix(east(0), 5, 0), fix(east(40), 5, 20000), fix([east(40)[0], north(15)[1]], 5, 30000)], need)?.deg, 0));

  let fire: (e: object) => void = () => {};
  Object.assign(globalThis, {
    DeviceOrientationEvent: function () {},
    document: { hidden: false, addEventListener() {} },
    addEventListener: (t: string, fn: (e: object) => void) => { if (t === 'deviceorientationabsolute') fire = fn; },
    removeEventListener() {},
  });
  const stop = onCompass(() => {});
  for (let i = 0; i < 5; i++) fire({ type: 'deviceorientationabsolute', alpha: 270, beta: 90, gamma: 0, absolute: true });
  const before = cameraNow(true)!.deg;
  for (let i = 0; i < 5; i++) fire({ type: 'deviceorientationabsolute', alpha: 0, beta: 25, gamma: 0, absolute: true });
  assert(Math.abs(angDiff(cameraNow(true)!.deg, before)) < 0.01 && Math.abs(angDiff(cameraNow()!.deg, before)) > 20);
  stop();
});

test('pinch-twist, geo & geom2d', () => {
  const v = (len: number, deg: number): FingerVector => ({
    x: len * Math.cos((deg * Math.PI) / 180), y: len * Math.sin((deg * Math.PI) / 180),
  });
  const runT = (from: FingerVector, steps: FingerVector[]) => {
    const t: Twist = { start: from, zoomed: false };
    return steps.findIndex((s) => twistStarts(t, s));
  };
  const path = (l0: number, l1: number, d1: number, n = 20) =>
    Array.from({ length: n }, (_, i) => v(l0 + ((l1 - l0) * (i + 1)) / n, (d1 * (i + 1)) / n));

  assert(close(turnDeg(v(100, 0), v(100, 30)), 30, 1e-9) && close(turnDeg(v(100, 30), v(100, 0)), -30, 1e-9));
  assert(close(Math.abs(turnDeg(v(100, 170), v(100, -170))), 20, 1e-9));
  assert(runT(v(200, 0), path(200, 500, 15)) === -1 && runT(v(400, 0), path(400, 150, -18)) === -1);
  assert(runT(v(200, 0), path(200, 600, 40)) === -1 && runT(v(300, 0), [v(300, 10), v(300, 19.5)]) === -1);
  assert(runT(v(300, 0), path(300, 310, 60)) === Math.ceil(TWIST_DEG / 3) - 1 && runT(v(120, 0), path(120, 130, -45)) >= 0);
  assert(runT(v(300, 0), [v(330, 5), v(345, 22)]) === 1 && close(needDeg(60), 47.75, 0.01) && needDeg(300) === TWIST_DEG);
  assert(runT(v(60, 0), [{ x: 68, y: 26 }]) === -1 && runT(v(60, 0), path(60, 64, 55)) >= 0);
  assert(runT(v(100, 0), [v(114, 10), v(128, 19), v(128, 40), v(128, 60)]) === 2 && runT(v(50, 0), [v(55, 12), v(120, 20), v(200, 50)]) === 2);
  assert(needDeg(10) === 90 && runT(v(200, 0), [v(220, 15), v(300, 12), v(300, 0), v(300, -60)]) === 3);
  const t: Twist = { start: v(200, 0), zoomed: false };
  assert(!twistStarts(t, v(200 * 2 ** ZOOM_LOCK + 1, 3)) && t.zoomed && !twistStarts(t, v(260, 90)));
  assert(!twistStarts({ start: { x: 0, y: 0 }, zoomed: false }, v(100, 45)) && !twistStarts({ start: v(100, 0), zoomed: false }, { x: 0, y: 0 }));

  const O: LngLat = [7.4474, 46.948], at = (e: number, n: number) => offset(O, e, n);
  const nearLL = (a: readonly number[], b: readonly number[], m = 0.01) => distM(a, b) <= m;
  assert(close(M_PER_DEG, 111194.93) && close(distKm([0, 0], [0, 1]) * 1000, M_PER_DEG, 1e-6) && close(distKm(O, [8.5402, 47.3782]), 95.47, 0.05));
  assert(close(distM(O, at(300, 400)), 500) && close(distM(O, at(800, -600)), distKm(O, at(800, -600)) * 1000) && close(kxAt(60), M_PER_DEG / 2, 1e-6));
  const bx = boxAround(O, 1000);
  assert(close(distM([bx[0], O[1]], [bx[2], O[1]]), 2000) && close(distM([O[0], bx[1]], [O[0], bx[3]]), 2000, 1e-6));
  assert(close(bearingDeg(O, at(0, 100)), 0, 1e-9) && close(bearingDeg(O, at(100, 0)), 90, 1e-9) && close(bearingDeg(O, at(0, -100)), 180, 1e-9));
  assert(close(bearingDeg(O, at(-100, 0)), 270, 1e-9) && close(bearingDeg(O, at(100, 100)), 45) && bearingDeg(O, O) === 0);
  assert(close(pathBearing([O, at(30, 0), at(30, 500)], false), bearingDeg(O, at(30, 10)), 0.05));
  assert(close(pathBearing([O, at(10, 0)], false), 90, 1e-6) && close(pathBearing([at(0, -100), O], true), 0, 1e-9));
  assert(pathBearing([O], false) === null && pathBearing([], true) === null && pathBearing([O, O], false) === null);
  assert(pathBearing([O, at(0, 40), at(0, 40)], false) === 0);

  const L: LngLat[] = [at(0, 0), at(100, 0), at(100, 0), at(100, 200)], cum = cumKm(L);
  assert(close(lengthKm(L), 0.3, 1e-6) && segAt(cum, 0.05) === 1 && segAt(cum, 0.2) === 3 && segAt(cum, 9) === 3);
  assert(nearLL(pointAtKm(L, cum, 0.05), at(50, 0)) && nearLL(pointAtKm(L, cum, 0.2), at(100, 100)) && nearLL(pointAtKm(L, cum, NaN), L[0]));
  const [bef, aft, cutAt] = splitAtKm(L, cum, 0.15);
  assert(nearLL(cutAt, at(100, 50)) && bef.length === 4 && aft.length === 2 && close(projectOnSeg(at(50, 10), L[0], L[1]).d, 10, 1e-3));
  const p1 = projectOnto(L, cum, at(110, 150))!;
  assert(close(p1.d, 10, 1e-3) && close(p1.km, 0.25, 1e-5) && p1.i === 2);
  const U: LngLat[] = [at(0, 0), at(100, 0), at(100, 20), at(0, 20)], cu = cumKm(U);
  assert(projectOnto(U, cu, at(50, 5))!.km < 0.1 && projectOnto(U, cu, at(50, 5), 0.12)!.km > 0.12);
  assert(projectOnto([], [], O) === null && close(projectOnto([O], [0], at(3, 4))!.d, 5, 0.001));
  const lf = localFrame(O), [fx, fy] = lf.toXY(at(120, -45));
  assert(close(fx, 120, 1e-6) && close(fy, -45, 1e-6) && nearLL(lf.toLL(fx, fy), at(120, -45), 1e-6));
  const sf = stationFrame([7.4391, 46.9488]).toXY([7.4401, 46.9498]);
  assert(close(sf[0], 111.32 * Math.cos((46.9488 * Math.PI) / 180), 1e-9) && close(sf[1], 110.54, 1e-9));
  assert(tileKey(O, 14) === '8530/5766' && close(tileLng(8530, 14), 7.4267578125, 1e-9));
  assert(close(mercY(tileLat(5766.5, 14)) * 2 ** 14, 5766.5, 1e-6) && tileOf([200, 89], 3).join() === '7,0');
  assert(tilesInBox([7.42, 46.94, 7.46, 46.96], 14).length === 6);
  assert(close(metresPerPixel(0, 0), 40075016.686 / 512, 1e-6) && close(metresPerPixel(60, 1), 40075016.686 / 2048, 1e-6));

  const sq: XY[] = [[0, 0], [10, 0], [10, 10], [0, 10]];
  assert(inRing(5, 5, sq) && !inRing(15, 5, sq) && inRing(5, 5, [...sq, sq[0]]) && segDist(5, 3, 0, 0, 10, 0) === 3);
  assert(segDist(-3, 4, 0, 0, 10, 0) === 5 && segT(5, 3, 0, 0, 10, 0) === 0.5 && lineDist(5, 12, sq) === 2 && lineDist(0, 0, []) === Infinity);
  const P = [[0, 0, 0], [10, 0, 1], [10, 10, 2]], pc = cumLength(P), nl = nearestOnLine(P, pc, 12, 4)!;
  assert(pc.join() === '0,10,20' && pointAtLength(P, pc, 15).join() === '10,5,1.5' && nl.s === 14 && nl.d === 2 && nl.i === 1 && nl.t === 0.4);

  const g = new SegmentGrid(5);
  g.addLine([[0, 0], [20, 0]], 7);
  g.add(0, 30, 20, 30, 8);
  let visits = 0;
  g.inBox(-1, -1, 21, 1, () => { visits++; });
  assert(visits === 1 && g.closest(10, 2, 3) === 0 && g.closest(10, 28, 3) === 1 && g.closest(10, 15, 3) === -1 && g.closest(10, 2, 3, 7) === -1);
  assert(g.tags[g.closest(10, 28, 3, 7)] === 8 && g.near(10, 1, 2, (i) => g.dist(i, 10, 1) < 2) && g.seg(1).join() === '0,30,20,30' && g.size === 2);
});

finish('map_geometry');
