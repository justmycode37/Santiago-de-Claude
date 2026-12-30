// 3D building tiles, bridge decks/shapes, tunnel depth, x-ray geometry, compass, pinch-twist, and geo/geom2d tests.
import fs from 'node:fs';
import { createRequire } from 'node:module';
import * as BT from '../src/building-tiles.ts';
import * as BD from '../src/bridge-decks.ts';
import * as XG from '../src/bridge-decks.ts';
import { loadRules } from '../src/rules.ts';
import * as CM from '../src/compass.ts';
import * as G from '../src/geo.ts';
import { TWIST_DEG, ZOOM_LOCK, needDeg, turnDeg, twistStarts, type FingerVector, type Twist } from '../src/geo.ts';
import {
  cumLength,
  inRing,
  lineDist,
  nearestOnLine,
  pointAtLength,
  segDist,
  SegmentGrid,
  segT,
  type XY,
} from '../src/geom2d.ts';
import { KIND } from '../src/bridge-decks.ts';
import { densifyPortals, runMesh, splitRun } from '../src/tunnel-ride.ts';
import { assert, deepEq, eq, finish, group, nothing, test, testAsync, withGlobals, withRules } from './test-util.mts';

withRules();
await loadRules();
const close = (a: number | null | undefined, b: number, tol = 0.01) => a != null && Math.abs(a - b) <= tol;
const sameLL = (p: LngLat, q: LngLat) => p[0] === q[0] && p[1] === q[1];
const slopeFns = (n: number, c: number, k: number, step: number) =>
  Array.from(
    { length: n },
    (_, a) => (x: number, y: number) =>
      c - k * (x * Math.cos((a * Math.PI) / step) + y * Math.sin((a * Math.PI) / step)),
  );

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
  root: {
    boundingVolume: {
      region: [0.1124855278350822, 0.7996693598163742, 0.1688218613180878, 0.8342953819889662, 186.5, 3705],
    },
  },
};
const SB2 = {
  root: {
    boundingVolume: {
      region: [0.1040118274090453, 0.8005554534866727, 0.1831240027021035, 0.8241716096914917, 277.6, 4563.2],
    },
  },
};

test('datasets, cells, overlap, camera culling, empty cells, pickCells, transforms, keys', () => {
  const found = BT.datasetTilesets(TROOT),
    ds = BT.datasetOf('sb3_0', found[1].url, SB3)!,
    sb2 = BT.datasetOf('sb2_0', found[0].url, SB2)!;
  const hb: LngLat = [8.5402, 47.3782],
    c = BT.cell(ds, 1329, 1610),
    around = BT.cellsAround([ds], hb, 300);
  const [mx0, my0] = BT.mercatorMetres(hb, [8.5512, 47.3701]),
    back = BT.mercatorLngLat(hb, mx0, my0);
  const cite: LngLat = [6.6355, 46.5235],
    big = BT.cell(sb2, ...BT.cellAt(sb2, ...cite)!),
    corner = G.offset([big.east, big.north], -20, -20);
  const mids = [new Float32Array([0, 0, 150, 60, -300, -100])],
    under = BT.cellsUnder([ds, sb2], big, mids);
  const pitch = (60 * Math.PI) / 180,
    eye = [0, -800, 600] as const,
    look = [0, Math.sin(pitch), -Math.cos(pitch)] as const;
  for (const [y0, y1, z, lk, want] of [
    [-60, 60, 0, look, false],
    [-1400, -1280, 0, look, true],
    [-1400, -1280, -1000, look, false],
    [-900, -700, 0, look, false],
    [-1400, -1280, 0, [0, 0, -1] as const, false],
  ] as const)
    eq(BT.behindEye(-60, y0, 60, y1, z, eye, lk), want);
  const e = new BT.EmptyCells(3),
    urls = ['1/1', '1/2', '1/3', '1/4'].map((k) => ds.base + '11/' + k + '.b3dm');
  assert(e.add(urls[0]) && !e.add(urls[0]) && e.has(urls[0]));
  for (const u of urls.slice(1)) e.add(u);
  const old = BT.BUILDINGS_BASE + '20250101/sb3_0/11/9/9.b3dm',
    again = new BT.EmptyCells();
  again.load([...e.list(), old], [ds, sb2]);
  const cells = [
    ['near', 300, true],
    ['far', 5000, true],
    ['behind', 100, false],
    ['mid', 900, true],
    ['nearest', 150, true],
  ].map(([key, d, on]) => ({ key: key as string, size: 120, d: d as number, on: on as boolean }));
  const pick = (maxCells: number, rank = false) =>
    BT.pickCells(cells, (x) => ({ eyeDist: x.d, onScreen: x.on, ...(rank ? { rank: -x.d } : {}) }), {
      focalPx: 1000,
      minPx: 36,
      maxCells,
    });
  const picked = pick(10),
    o: LngLat = [8.54, 47.378],
    p = G.offset(o, 100, 50),
    out = new Float64Array(3),
    [mx, my] = BT.mercatorMetres(o, p);
  BT.enuFrame(o)(...BT.toEcef(p[0], p[1], 10), out, 0);
  const m = BT.nodeMatrix({ translation: [1, 2, 3], rotation: [0, 0, Math.SQRT1_2, Math.SQRT1_2], scale: [2, 2, 2] });
  const m2 = BT.nodeMatrix({ matrix: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1] });
  assert(
    found.length === 3 &&
      found[1].name === 'sb3_0' &&
      ds.level === 11 &&
      ds.base === BT.BUILDINGS_BASE + '20261116/sb3_0/' &&
      BT.datasetOf('sb9_9', found[2].url, SB3) === null &&
      BT.datasetOf('sb3_0', found[1].url, { root: {} }) === null &&
      c.url === BT.BUILDINGS_BASE + '20261116/sb3_0/11/1329/1610.b3dm' &&
      c.key === 'sb3_0/1329/1610' &&
      c.west <= hb[0] &&
      hb[0] < c.east &&
      c.south <= hb[1] &&
      hb[1] < c.north &&
      BT.cellAt(ds, 5.9, 46) === null &&
      BT.cellAt(ds, 8.5, 48.5) === null &&
      close(c.west, 8.539571, 1e-6) &&
      close(c.south, 47.377308, 1e-6) &&
      close(c.east, 8.541147, 1e-6) &&
      close(c.north, 47.378277, 1e-6) &&
      close(c.size, 119, 1.5) &&
      around.some((x) => x.key === c.key) &&
      around.every((x) => BT.boxDistance(x, hb) <= 300) &&
      around.length > 25 &&
      around.length < 40 &&
      new Set(around.map((x) => x.key)).size === around.length &&
      BT.boxDistance(c, hb) === 0 &&
      close(BT.boxDistance(c, G.offset([c.east, hb[1]], 100, 0)), 100, 0.5) &&
      close(back[0], 8.5512, 1e-9) &&
      close(back[1], 47.3701, 1e-9) &&
      big.key === 'sb2_0/76/247' &&
      big.level === 9 &&
      close(big.size, 678, 10) &&
      BT.cellAt(ds, ...cite) !== null &&
      G.distM(big.center, corner) > 300 &&
      BT.cellsAround([sb2], corner, 300).some((x) => x.key === big.key) &&
      BT.cellsAround([sb2], corner, 0)
        .map((x) => x.key)
        .join() === big.key &&
      under.size === 3 &&
      [
        [0, 0],
        [150, 60],
        [-300, -100],
      ].every(([x, y]) => under.has(`sb3_0/${BT.cellAt(ds, ...BT.mercatorLngLat(big.center, x, y))!.join('/')}`)) &&
      BT.cellsUnder([ds, sb2], BT.cell(ds, ...BT.cellAt(ds, ...cite)!), mids).size === 0 &&
      e.size === 3 &&
      !e.has(urls[0]) &&
      e.has(urls[3]) &&
      again.size === 3 &&
      !again.has(old) &&
      picked.map((x) => x.key).join() === 'nearest,near,mid' &&
      picked[0].eyeDist === 150 &&
      pick(2).length === 2 &&
      pick(2, true)
        .map((x) => x.key)
        .join() === 'mid,near' &&
      close(out[0], 100, 0.3) &&
      close(out[1], 50, 0.15) &&
      close(out[2], 10, 0.01) &&
      close(mx, out[0], 0.005) &&
      close(my, out[1], 0.005) &&
      close(m[0] + m[12], 1, 1e-9) &&
      close(m[1] + m[13], 4, 1e-9) &&
      close(m[2] + m[14], 3, 1e-9) &&
      m2[13] === 6,
  );
  const kIn = [
    'ID_213EE396-847F-4AFA-A409-111BA7555F59',
    '213ee396-847f-4afa',
    'ID_{213EE396-847F-4AFA-A409-111BA7555F59}',
    undefined,
    '',
    42,
    'ID_xyz',
  ];
  eq(
    [BT.cellAt(ds, ...hb), ...kIn.map(BT.buildingKey)],
    [[1329, 1610], 0x213ee396847f, 0x213ee396847f, 0x213ee396847f, 0, 0, 0, 0],
  );
});

test('synthetic building meshes, flat floor on slope, wallFeet rules', () => {
  type Box = { x: [number, number]; y: [number, number]; z: [number, number]; leave?: string };
  const bx = (x: [number, number], y: [number, number], z: [number, number], leave?: string): Box => ({
    x,
    y,
    z,
    leave,
  });
  const qz = (x0: number, x1: number, y0: number, y1: number, z: number) => [
    [x0, y0, z],
    [x1, y0, z],
    [x1, y1, z],
    [x0, y1, z],
  ];
  const buildMesh = (
    o: LngLat,
    boxes: Box[],
    more: number[][][] = [],
    batch: Record<string, unknown[]> = {},
    dbl = false,
  ) => {
    const [rx, ry, rz] = BT.toEcef(o[0], o[1], 400),
      positions: number[] = [],
      indices: number[] = [];
    const corner = ([x, y, z]: number[]) => {
      const [lng, lat] = BT.mercatorLngLat(o, x, y),
        [X, Y, Z] = BT.toEcef(lng, lat, 400 + z);
      return (positions.push(X - rx, Z - rz, -(Y - ry)), positions.length / 3 - 1);
    };
    const quad = (q: number[][]) => {
      const [a, b, c, d] = q.map(corner);
      indices.push(a, b, c, a, c, d, ...(dbl ? [a, c, b, a, d, c] : []));
    };
    const wX = (x: number, y0: number, y1: number, z0: number, z1: number) => [
      [x, y0, z0],
      [x, y1, z0],
      [x, y1, z1],
      [x, y0, z1],
    ];
    const wY = (x0: number, x1: number, y: number, z0: number, z1: number) => [
      [x0, y, z0],
      [x1, y, z0],
      [x1, y, z1],
      [x0, y, z1],
    ];
    for (const {
      x: [x0, x1],
      y: [y0, y1],
      z: [z0, z1],
      leave = '',
    } of boxes)
      for (const [f, q] of [
        ['b', qz(x0, x1, y0, y1, z0)],
        ['t', qz(x0, x1, y0, y1, z1)],
        ['w', wX(x0, y0, y1, z0, z1)],
        ['e', wX(x1, y0, y1, z0, z1)],
        ['s', wY(x0, x1, y0, z0, z1)],
        ['n', wY(x0, x1, y1, z0, z1)],
      ] as [string, number[][]][])
        if (!leave.includes(f)) quad(q);
    more.forEach(quad);
    const prim = [{ data: new Uint8Array(), position: 0, batchId: 0, matrix: BT.nodeMatrix({}) }];
    return BT.tileMesh(
      { rtc: [rx, ry, rz], batchLength: 1, batch, gltf: {}, bin: new Uint8Array() },
      prim,
      [
        {
          positions: new Float32Array(positions),
          indices: Uint32Array.from(indices),
          batchIds: new Float32Array(positions.length / 3),
        },
      ],
      o,
    );
  };
  const mesh = buildMesh(
      [8.54, 47.378],
      [bx([-5, 5], [-5, 5], [0, 8])],
      [],
      { GELAENDEPUNKT: [352], DACH_MAX: [360] },
      true,
    ),
    part = mesh.parts[0];
  const verts = Array.from(
    { length: part.positions.length / 4 },
    (_, k) => [part.positions[k * 4], part.positions[k * 4 + 2], part.positions[k * 4 + 3] >= BT.FOOT] as const,
  );
  const slopePart = buildMesh([6.6355, 46.5235], [bx([202, 222], [206, 218], [0, 9])]).parts[0],
    floor = [
      [202, 206],
      [222, 206],
      [222, 218],
      [202, 218],
    ];
  const got = new Set(
    Array.from(
      { length: BT.FOOT_POINTS },
      (_, k) => `${Math.round(slopePart.lowest[k * 2])},${Math.round(slopePart.lowest[k * 2 + 1])}`,
    ),
  );
  assert(
    mesh.buildings === 1 &&
      mesh.parts.length === 1 &&
      mesh.triangles === 12 &&
      verts.length === 8 &&
      Math.min(...verts.map((v) => v[0])) === -50 &&
      Math.max(...verts.map((v) => v[0])) === 50 &&
      Math.min(...verts.map((v) => v[1])) === 0 &&
      Math.max(...verts.map((v) => v[1])) === 80 &&
      verts.filter((v) => v[2]).length === 4 &&
      verts.every((v) => v[2] === (v[1] === 0)) &&
      close(part.centers[0], 0) &&
      close(part.centers[1], 0) &&
      close(part.heights[0], 8) &&
      close(mesh.top, 8) &&
      part.lowest.length === BT.FOOT_POINTS * 2 &&
      part.indices.every((i) => i < 8) &&
      floor.every(([x, y]) => got.has(`${x},${y}`)) &&
      BT.footGround(
        Array(16)
          .fill(0)
          .map((_, i) => (i % 2 ? 2 : 1)),
        0,
        (x, y) => x * 10 + y,
      ) === 12 &&
      slopeFns(16, 500, 0.15, 8).every(
        (g) => BT.footGround(slopePart.lowest, 0, g) - Math.min(...floor.map(([x, y]) => g(x, y))) < 0.01,
      ),
  );
  const feetOf = (boxes: Box[], kind?: string, more: number[][][] = [], batch: Record<string, unknown[]> = {}) => {
    const p = buildMesh([8.5476, 47.3763], boxes, more, kind ? { ...batch, OBJEKTART: [kind] } : batch).parts[0];
    return Array.from({ length: p.positions.length / 4 }, (_, i) => i * 4)
      .filter((i) => p.positions[i + 3] >= BT.FOOT)
      .map((i) => [0, 1, 2].map((k) => Math.round(p.positions[i + k] / 10)).join(','))
      .sort();
  };
  const ground = ['-10,-5,0', '-10,5,0', '0,-5,0', '0,5,0'],
    block = bx([-10, 0], [-5, 5], [0, 20], 'b'),
    wing = bx([0, 10], [-4, 4], [12, 20], 'w');
  for (const [bs, k, more, batch, want] of [
    [[block, wing], undefined, [], {}, [...ground, '0,-4,12', '0,4,12', '10,-4,12', '10,4,12'].sort()],
    [[block, wing], 'Flugdach', [], {}, ground],
    [[block, wing], 'Verbindungsbrücke', [], {}, ground],
    [[block, wing], 'Verbindungsbruecke', [], {}, ground],
    [[bx([0, 10], [-4, 4], [0, 8])], undefined, [], { DACH_MAX: [520], GELAENDEPUNKT: [500] }, []],
    [
      [bx([-10, 10], [-10, 10], [0, 20], 'bt'), bx([-3, 3], [-3, 3], [5, 20], 't')],
      undefined,
      [qz(-10, 10, 3, 10, 20), qz(-10, 10, -10, -3, 20), qz(-10, -3, -3, 3, 20), qz(3, 10, -3, 3, 20)],
      {},
      ['-10,-10,0', '-10,10,0', '10,-10,0', '10,10,0'],
    ],
    [
      [bx([-10, 0], [-5, 5], [0, 10], 'bt'), bx([-10, 5], [-5, 5], [10, 20], 'b')],
      undefined,
      [qz(0, 5, -5, 5, 10)],
      {},
      ground,
    ],
    [[bx([-10, 0], [-5, 5], [0, 8], 'bt'), bx([-11, 1], [-6, 6], [8, 8.3])], undefined, [], {}, ground],
  ] as [Box[], string | undefined, number[][][], Record<string, unknown[]>, string[]][])
    eq(feetOf(bs, k, more, batch), want);
});

await testAsync('real swissBUILDINGS3D 3.0 b3dm cell decoded with Draco', async () => {
  const raw = fs.readFileSync(
    new URL('../../../shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm', import.meta.url),
  );
  const tile = BT.parseB3dm(raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer),
    prims = BT.dracoPrimitives(tile);
  assert(
    tile.batchLength === 3 &&
      tile.rtc.every((v) => Math.abs(v) > 1e5) &&
      prims.length >= 1 &&
      prims.every((p) => p.data.length > 0 && p.batchId != null),
  );
  eq(tile.batch.OBJEKTART, ['Offenes Gebaeude', 'Gebaeude Einzelhaus', 'Gebaeude Einzelhaus']);
  const d: any = await createRequire(import.meta.url)('draco3d').createDecoderModule({});
  const decoded = prims.map((p): BT.DecodedMesh => {
    const dec = new d.Decoder(),
      buf = new d.DecoderBuffer(),
      m = new d.Mesh();
    buf.Init(new Int8Array(p.data.buffer, p.data.byteOffset, p.data.byteLength), p.data.byteLength);
    if (!dec.DecodeBufferToMesh(buf, m).ok()) throw new Error('Draco');
    const n = m.num_points(),
      f = m.num_faces(),
      attr = (id: number) => {
        const a = dec.GetAttributeByUniqueId(m, id),
          sz = n * a.num_components() * 4,
          ptr = d._malloc(sz);
        dec.GetAttributeDataArrayForAllPoints(m, a, d.DT_FLOAT32, sz, ptr);
        return ((o: Float32Array) => (d._free(ptr), o))(new Float32Array(d.HEAPF32.buffer, ptr, sz / 4).slice());
      };
    const ptr = d._malloc(f * 12);
    dec.GetTrianglesUInt32Array(m, f * 12, ptr);
    const indices = new Uint32Array(d.HEAPU32.buffer, ptr, f * 3).slice(),
      res = { positions: attr(p.position), indices, batchIds: attr(p.batchId!) };
    return (d._free(ptr), d.destroy(m), d.destroy(buf), d.destroy(dec), res);
  });
  const sb3 = BT.datasetOf('sb3_0', BT.datasetTilesets(TROOT)[1].url, SB3)!,
    mesh = BT.tileMesh(tile, prims, decoded, BT.cell(sb3, 1320, 1630).center),
    part = mesh.parts[0];
  const srcTris = decoded.reduce((n, m) => n + m.indices.length / 3, 0),
    srcPts = decoded.reduce((n, m) => n + m.positions.length / 3, 0);
  const pos = part.positions,
    nv = pos.length / 4,
    ids = tile.batch['gml:id'] as string[];
  const vs = Array.from(
    { length: nv },
    (_, k) => [pos[k * 4], pos[k * 4 + 1], pos[k * 4 + 2], pos[k * 4 + 3]] as const,
  );
  assert(
    mesh.buildings === 3 &&
      mesh.parts.length === 1 &&
      part.centers.length === 6 &&
      mesh.triangles > 0 &&
      mesh.triangles <= srcTris &&
      nv < srcPts / 2 &&
      vs.every(([x, y]) => Math.abs(x) <= 900 && Math.abs(y) <= 900) &&
      Math.min(...vs.map((v) => v[2])) >= -5 &&
      vs.some((v) => v[3] >= BT.FOOT) &&
      part.keys.length === 3 &&
      [...part.keys].every((k, b) => k > 0 && k === BT.buildingKey(ids[b])) &&
      close(part.heights[1], 24.16, 0.1) &&
      close(part.heights[2], 20.53, 0.1) &&
      close(part.heights[0], 5.87, 0.15) &&
      part.indices.every((i) => i < nv) &&
      BT.tileBytes(mesh) === pos.byteLength + part.indices.byteLength &&
      BT.tileBytes(mesh) < raw.length * 4 &&
      BT.PART_BUILDINGS % 4 === 0 &&
      BT.FOOT > BT.PART_BUILDINGS,
  );
  for (const b of [1, 2]) {
    const foot = vs
      .filter((v) => v[3] === b + BT.FOOT && v[2] === 0)
      .map(([x, y]): [number, number] => [x / 10, y / 10]);
    const pts = Array.from({ length: BT.FOOT_POINTS }, (_, k) => [
      part.lowest[(b * BT.FOOT_POINTS + k) * 2],
      part.lowest[(b * BT.FOOT_POINTS + k) * 2 + 1],
    ]);
    assert(
      pts.every(([x, y]) => foot.some(([fx, fy]) => Math.abs(fx - x) <= 0.051 && Math.abs(fy - y) <= 0.051)) &&
        slopeFns(8, 0, 0.2, 4).every(
          (g) => BT.footGround(part.lowest, b, g) - Math.min(...foot.map(([x, y]) => g(x, y))) < 0.05,
        ),
    );
  }
});

group('Bridges, tunnels & x-ray geometry');
test('bridge-decks: chains, ends, switches, nearestBridge, real bridges, grouping, memberDeck, deckFloor, clipToBox', () => {
  const ky = 1 / G.M_PER_DEG,
    kx = 1 / G.kxAt(46),
    A: LngLat = [7, 46],
    M: LngLat = [7.001, 46],
    B: LngLat = [7.002, 46];
  const seg = (pts: LngLat[], cls = 'rail') => ({ cls, pts });
  const solidAt = (x: { pts: LngLat[]; solidA: boolean; solidB: boolean }, q: LngLat) =>
    sameLL(x.pts[0], q) ? x.solidA : x.solidB;
  const bc = (s: { cls: string; pts: LngLat[] }[], ts: LngLat[] = [], fn: (p: LngLat) => boolean = () => false) =>
    BD.bridgeChains(s, ts, fn);
  const cut = [seg([A, M]), seg([B, M])],
    [b] = bc(cut),
    twice = bc([seg([A, M]), seg([M, A])]);
  const [bt] = bc(cut, [[B[0], B[1] + 2 * ky]]),
    [bt5] = bc(cut, [[B[0], B[1] + 5 * ky]]),
    [bd] = bc(cut, [], (p) => p[0] === 7);
  const three = [seg([A, M]), seg([M, B]), seg([M, [7.001, 46.001]])],
    ts = bc(three);
  const branch = ts.find((x) => x.pts.length === 2 && (sameLL(x.pts[0], M) || sameLL(x.pts[1], M)))!,
    other = bc([seg([A, M]), seg([M, B], 'minor')]);
  const P: LngLat = [M[0] + 0.6 * kx, M[1]],
    ns = bc([
      seg([
        [7.0015, 45.999],
        [7.0015, 46.0005],
      ]),
    ]),
    ew = bc(cut),
    all = [...ns, ...ew],
    ewb = ew[0],
    fromA = sameLL(ewb.pts[0], A);
  const nb = (q: LngLat, dir: LngLat, max?: number) => BD.nearestBridge(all, q, q, dir, max),
    east = (q: LngLat): LngLat => [q[0] + 10 * kx, q[1]];
  const p: LngLat = [7.0005, 46 + 3 * ky],
    off: LngLat = [7.0005, 46 + 10 * ky],
    pastB: LngLat = [B[0] + 5 * kx, 46],
    beforeA: LngLat = [A[0] - 5 * kx, 46];
  const onNs: LngLat = [7.0015 + 2 * kx, 45.9995];
  assert(
    b.pts.length === 3 &&
      ((sameLL(b.pts[0], A) && sameLL(b.pts[2], B)) || (sameLL(b.pts[0], B) && sameLL(b.pts[2], A))) &&
      close(b.along[2], G.distM(A, B)) &&
      close(b.along[1], G.distM(A, M)) &&
      b.along[0] === 0 &&
      b.box.join() === '7,46,7.002,46' &&
      b.cls === 'rail' &&
      b.solidA &&
      b.solidB &&
      bc([seg([A, M]), seg([[M[0] + 0.5 * kx, 46], B])]).length === 1 &&
      bc([seg([A, M]), seg([[M[0] + 2 * kx, 46], B])]).length === 2 &&
      twice.length === 1 &&
      twice[0].pts.length === 2 &&
      twice[0].solidA &&
      twice[0].solidB &&
      bc([seg([A, M]), seg([A, M], 'minor')]).length === 2 &&
      !solidAt(bt, B) &&
      solidAt(bt, A) &&
      bt5.solidA &&
      bt5.solidB &&
      !solidAt(bd, A) &&
      solidAt(bd, B) &&
      ts.length === 2 &&
      close(
        ts.reduce((s, x) => s + x.along.at(-1)!, 0),
        three.reduce((s, x) => s + G.distM(x.pts[0], x.pts[1]), 0),
      ) &&
      (sameLL(branch.pts[0], M) ? !branch.solidA && branch.solidB : !branch.solidB && branch.solidA) &&
      other.length === 2 &&
      other.every((x) => !solidAt(x, M)) &&
      sameLL(bc([seg([A, M]), seg([P, M])])[0].pts.at(-1)!, P) &&
      bc([seg([A, A, M])])[0].pts.length === 2 &&
      nb(p, east(p))?.bridge === ewb &&
      close(nb(p, east(p))?.s, fromA ? G.distM(A, [7.0005, 46]) : G.distM(A, B) - G.distM(A, [7.0005, 46]), 0.1) &&
      nb(p, [p[0], p[1] + 10 * ky]) === null &&
      nb(p, p)?.bridge === ewb &&
      nb(off, east(off)) === null &&
      nb(off, east(off), 12)?.bridge === ewb &&
      close(nb(pastB, east(pastB))?.s, fromA ? G.distM(A, B) : 0) &&
      close(nb(beforeA, east(beforeA))?.s, fromA ? 0 : G.distM(A, B)) &&
      nb(onNs, [onNs[0], onNs[1] - 10 * ky])?.bridge === ns[0],
  );

  const enc = (pts: [number, number, number][]) =>
    pts
      .map(([x, y, h]) => [Math.round(x * 1e6), Math.round(y * 1e6), Math.round(h * 10)])
      .flatMap((v, k, q) => (k ? v.map((c, j) => c - q[k - 1][j]) : v));
  const R = 200,
    arc = (n: number): [number, number, number][] =>
      Array.from({ length: n + 1 }, (_, k) => [
        7 + R * Math.cos(((k / n) * Math.PI) / 2) * kx,
        46 + R * Math.sin(((k / n) * Math.PI) / 2) * ky,
        600 + (10 * k) / n,
      ]);
  const reals = BD.decodeBridges({
    bridges: [
      { i: 1, c: 'rail', s: 'arch', p: enc(arc(24)) },
      {
        i: 2,
        c: 'road',
        s: 'beam',
        p: enc([
          [7.01, 46 + 12 * ky, 500],
          [7.01 + 100 * kx, 46 + 12 * ky, 504],
        ]),
      },
      { i: 3, c: 'other', p: enc([[7.02, 46, 1]]) },
    ],
  } as BD.RealBridgeFile);
  const chain = (pts: LngLat[], cls = 'minor') => bc([seg(pts, cls)])[0],
    f64 = (v: number) => new Float64Array(2).fill(v);
  const rdPts = (xs: number[], dy: number | ((k: number) => number) = 12) =>
    xs.map((m, k): LngLat => [7.01 + m * kx, 46 + (typeof dy === 'function' ? dy(k) : dy) * ky]);
  const curved = chain(
      arc(5)
        .reverse()
        .map(([x, y]) => [x, y]),
      'rail',
    ),
    tOn = chain(rdPts([0, 50, 100]), 'transit'),
    closeB = chain(rdPts([0, 50, 100], 9));
  const part = chain(rdPts([0, 25, 50, 100, 140])),
    gap = chain(rdPts([0, 25, 50, 75, 100], (k) => (k === 2 ? 30 : 12)));
  const misses = [
    chain(rdPts([0, 50, 100]), 'rail'),
    chain(arc(5).map(([x, y]) => [x, y])),
    chain(rdPts([0, 50, 100], 0)),
    chain([
      [7.01 + 50 * kx, 46 - 50 * ky],
      [7.01 + 50 * kx, 46 + 12 * ky],
      [7.01 + 50 * kx, 46 + 60 * ky],
    ]),
    chain(rdPts([0, 50, 100, 140, 180, 220])),
  ];
  for (const x of [curved, tOn, closeB, part, gap, ...misses]) BD.matchReal(x, reals);
  const ph = part.real && (sameLL(part.pts[0], [7.01, 46 + 12 * ky]) ? [...part.real] : [...part.real].reverse());
  const gh = gap.real && (sameLL(gap.pts[0], [7.01, 46 + 12 * ky]) ? [...gap.real] : [...gap.real].reverse()),
    kept = closeB.real;
  BD.matchReal(closeB, reals);
  assert(
    reals.length === 2 &&
      reals[0].i === 1 &&
      reals[0].s === 'arch' &&
      reals[1].s === 'beam' &&
      close(reals[0].along[24], (Math.PI / 2) * R, 0.5) &&
      close(reals[0].h[24], 610) &&
      curved.real &&
      close(curved.real[0], 610, 0.05) &&
      close(curved.real[5], 600, 0.05) &&
      curved.structure === 'arch' &&
      misses.every((x) => x.real === null) &&
      !!tOn.real &&
      closeB.real === kept &&
      close(closeB.real![1], 502) &&
      closeB.structure === 'beam' &&
      ph &&
      close(ph[0], 500) &&
      close(ph[3], 504) &&
      close(ph[4], 504) &&
      gh &&
      close(gh[2], 502, 0.1),
  );
  BD.matchReal(curved, []);
  const line = (cls: string, ...xy: [number, number][]) =>
    chain(
      xy.map(([x, y]): LngLat => [7 + x * kx, 46 + y * ky]),
      cls,
    );
  const sec = (...xy: [number, number][]) => line('secondary', ...xy),
    grp = (...bs: ReturnType<typeof line>[]) => (BD.groupBridges(bs), bs);
  const [e1, w1] = grp(sec([0, 0], [100, 0], [200, 0]), sec([20, 9], [170, 9]));
  assert(
    curved.real === null &&
      e1.group &&
      e1.group === w1.group &&
      e1.group.spine === e1 &&
      close(w1.widen, 1, 0.05) &&
      close(w1.spineS?.[0], 20, 0.1) &&
      close(w1.spineS?.[1], 170, 0.1),
  );
  const [rl, rd] = grp(line('rail', [0, 0], [200, 0]), sec([0, 20], [200, 20])),
    cr = sec([100, -100], [100, 100]);
  const gA = Object.assign(sec([0, 0], [200, 0]), { real: f64(500) }),
    gB = Object.assign(sec([0, 9], [200, 9]), { real: f64(505) });
  for (const bs of [[e1], [rl, cr], [gA, gB]]) BD.groupBridges(bs);
  assert(
    !e1.group && e1.widen === undefined && e1.spineS === undefined && !rl.group && !rd.group && !cr.group && !gA.group,
  );
  gB.real = f64(501);
  const [, sl] = grp(sec([0, 0], [150, 0], [300, 0]), sec([0, 9], [60, 9], [120, 9], [200, 60])),
    [, sh] = grp(sec([0, 0], [300, 0]), sec([0, 9], [100, 9], [110, 80]));
  const [ms] = grp(Object.assign(sec([0, 0], [200, 0]), { real: f64(500) }), line('footway', [0, 6], [205, 6]));
  const [ft2, r2, tr2] = grp(
    Object.assign(line('footway', [10, 11.2], [190, 11.2]), { structure: 'beam' }),
    Object.assign(sec([0, 0], [200, 0]), { structure: 'arch' }),
    Object.assign(line('transit', [0, 6.5], [180, 6.5]), { structure: 'arch' }),
  );
  BD.groupBridges([gA, gB]);
  assert(
    gA.group === gB.group &&
      sl.group?.spine !== sl &&
      close(sl.spineS?.[2], 120, 0.1) &&
      Number.isNaN(sl.spineS?.[3]) &&
      close(sh.spineS?.[1], 100, 0.1) &&
      Number.isNaN(sh.spineS?.[2]) &&
      ms.group?.spine === ms &&
      r2.group === tr2.group &&
      r2.group === ft2.group &&
      r2.group!.structure === 'arch' &&
      close(ft2.spineS?.[0], 10, 0.1) &&
      close(r2.widen, 0.5, 0.05),
  );
  for (const bs of [[], [r2]]) BD.groupBridges(bs);
  const own = () => 0,
    sp = (s: number) => s,
    md1 = BD.memberDeck([0, 50, 100], Float64Array.of(100, 50, 0), own, sp);
  const md2 = BD.memberDeck([0, 50, 100], Float64Array.of(0, 50, NaN), own, () => 10),
    md3 = BD.memberDeck([0, 50, 100], Float64Array.of(NaN, 50, 100), own, () => 10);
  const fl = BD.deckFloor([0, 5, 10, 15], [100, 0, 110, 0], 0.5),
    gClip = BD.clipToBox(
      [
        [6.99, 46.005],
        [7.005, 46.005],
        [7.005, 46.02],
      ],
      [7, 46, 7.01, 46.01],
    );
  assert(
    !r2.group &&
      close(md1(10), 90) &&
      close(md1(100), 0) &&
      close(md2(20), 10) &&
      close(md2(45), 5) &&
      close(md2(50), 0) &&
      BD.memberDeck([0, 50], Float64Array.of(NaN, NaN), own, sp) === own &&
      close(md3(-5), 0) &&
      close(md3(55), 5) &&
      close(md3(120), 10) &&
      [0, 2.5, 5, 10, 15].every((s) => Number.isFinite(fl(s))) &&
      close(fl(0), 100.5) &&
      close(fl(5), 105.5) &&
      close(fl(15), 110.5) &&
      BD.deckFloor([0, 10], [0, 0], 0.5)(5) === -Infinity &&
      gClip.length === 1 &&
      sameLL(gClip[0][0], [7, 46.005]) &&
      close(gClip[0][2][1], 46.01, 1e-12),
  );
  eq(
    [
      ['rail', 'transit', 'secondary', 'footway'].map(BD.widthOf),
      BD.clipToBox(
        [
          [-1, 0.5],
          [2, 0.5],
        ],
        [0, 0, 1, 1],
      ),
      BD.clipToBox(
        [
          [0.5, 0.5],
          [2, 0.5],
          [2, 0.7],
          [0.5, 0.7],
        ],
        [0, 0, 1, 1],
      ),
      BD.clipToBox(
        [
          [2, 2],
          [3, 3],
        ],
        [0, 0, 1, 1],
      ),
      BD.clipToBox(
        [
          [100, 100],
          [200, 100],
        ],
        [0, 0, 4096, 4096],
      ),
    ],
    [
      [5, 4, 7, 3.4],
      [
        [
          [0, 0.5],
          [1, 0.5],
        ],
      ],
      [
        [
          [0.5, 0.5],
          [1, 0.5],
        ],
        [
          [1, 0.7],
          [0.5, 0.7],
        ],
      ],
      [],
      [
        [
          [100, 100],
          [200, 100],
        ],
      ],
    ],
  );
});

test('a ride in a tunnel, tilted: pale behind a found portal only, split where you are, each piece with its depths', () => {
  const xyz = [0, 30, 100, 300].map((x) => [x, 0, -x / 10]),
    both = densifyPortals(xyz, true, true);
  deepEq([both.at[0], both.at.at(-1), both.deep[0], both.deep.at(-1)], [0, 300, 0, 0]);
  assert(
    both.at.every((d, i) => !i || d > both.at[i - 1]) && both.pts.every((p, i) => close(p[0], both.at[i], 1e-9)),
    'in order, on the line',
  );
  assert(
    both.at.every((d, i) => (d >= 40 && d <= 260 ? both.deep[i] === 1 : both.deep[i] < 1)),
    'the ramp: 40 m',
  );
  assert(
    both.pts.every((p) => close(p[2], -p[0] / 10, 1e-9)),
    'the height between two points',
  );
  deepEq(densifyPortals(xyz, false, false), { pts: xyz, deep: [1, 1, 1, 1], at: [0, 30, 100, 300] }, 'no portal');
  const end = densifyPortals(xyz, false, true);
  assert(end.deep[0] === 1 && end.deep.at(-1) === 0, 'only the end found');
  const short = densifyPortals(
    [
      [0, 0, 0],
      [30, 0, 0],
    ],
    true,
    true,
  ); // prettier-ignore
  assert(Math.max(...short.deep) < 0.5 && short.at.includes(15), 'a short one is deepest in its middle');

  const [done, rest] = splitRun(both, 0.05);
  deepEq([done!.at.at(-1), rest!.at[0], done!.pts.at(-1), done!.deep.at(-1)], [15, 15, rest!.pts[0], rest!.deep[0]]);
  eq(done!.at.length + rest!.at.length, both.at.length + 2);
  deepEq(
    [splitRun(both, 0), splitRun(both, 1)],
    [
      [null, both],
      [both, null],
    ],
  ); // prettier-ignore

  const kindOf = (m: { mesh: { lines: Float32Array } }) =>
    Array.from({ length: m.mesh.lines.length / 13 }, (_, i) => m.mesh.lines[i * 13 + 12]);
  const twice = {
    pts: [...both.pts.slice(0, 2), ...both.pts.slice(1)],
    at: [],
    deep: [...both.deep.slice(0, 2), ...both.deep.slice(1)],
  }; // prettier-ignore
  for (const run of [both, end, short, done!, rest!, twice])
    for (const casing of [true, false]) {
      const m = runMesh(run, casing),
        kinds = kindOf(m),
        deepAt = new Map(run.pts.map((p, i) => [Math.fround(p[0]), Math.fround(run.deep[i])]));
      eq(m.depths.length, kinds.length * 2, 'a pair for each piece');
      kinds.forEach((_, i) =>
        deepEq(
          [m.depths[2 * i], m.depths[2 * i + 1]],
          [deepAt.get(m.mesh.lines[i * 13 + 3]), deepAt.get(m.mesh.lines[i * 13 + 6])],
        ),
      );
      const rims = kinds.flatMap((k, i) => (k === KIND.walkCasing ? [m.depths[2 * i], m.depths[2 * i + 1]] : []));
      assert(casing ? rims.length > 0 && rims.every((d, i) => d < 1 || rims[i ^ 1] < 1) : !rims.length, 'the casing');
    }
});
test('bridge-shapes, tunnel-depth, and xray-geometry', () => {
  const {
    COVER,
    DEPTH,
    GRADE,
    KIND,
    LINE_ORDER,
    MeshBuilder,
    RAMP,
    bridgeProfile,
    sloped,
    stairTreads,
    tunnelLine,
    tunnelPortals,
    tunnelProfile,
    tunnelSpot,
  } = XG;
  const nd = BD.nodesOf([0, 136], 20),
    nt = BD.nodesOf([0, 20, 80, 100], 10),
    half = BD.archCurve(16, 8, 8),
    flat = BD.archCurve(20, 4, 8),
    rad = (100 + 16) / 8;
  const ts = BD.towersOf('suspension', 200),
    top = BD.towerHeight('suspension', 200, ts),
    u8 = (...xs: number[]) => Uint8Array.from(xs);
  eq(
    [
      BD.archRise(16, 30),
      BD.archRise(16, 5),
      BD.archRise(16, 3),
      BD.archRise(6, 1.5),
      BD.archRise(0, 10),
      ts,
      BD.towersOf('cable-stayed', 100),
      BD.towersOf('cable-stayed', 400),
    ],
    [8, 5, null, null, null, [40, 160], [50], [100, 300]],
  );
  const prof = (len: number, g: (s: number) => number | null, a = true, b = true, step = 50) => {
    const al = Array.from({ length: Math.floor(len / step) + 1 }, (_, i) => i * step),
      gr = al.map(g);
    return { al, gr, h: tunnelProfile(al, gr, a, b) };
  };
  const c1 = prof(2000, () => 500).h,
    mg = (s: number) => 1200 + (20 * s) / 14000 + 1700 * Math.sin((Math.PI * s) / 14000),
    mt = prof(14000, mg);
  const cutM = tunnelProfile(mt.al.slice(0, 141), mt.gr.slice(0, 141), true, false)(7000, mg(7000))!,
    oz = prof(1500, (s) => 520 - s / 100, false, false).h(750, 512.5)!;
  const al57 = Array.from({ length: 1426 }, (_, i) => i * 40),
    gr57 = al57.map((s) => 600 + 2000 * Math.sin((Math.PI * s) / 57000));
  const t0 = performance.now(),
    h57 = tunnelProfile(al57, gr57, true, true);
  const pts: LngLat[] = [
      [7, 46],
      [7.001, 46],
      [7.002, 46],
      [7.003, 46],
      [7.004, 46],
    ],
    cum = [0, 0.077, 0.154, 0.231, 0.308];
  const sp1 = tunnelSpot(pts, cum, u8(0, 1, 1, 1, 0), 0.154)!,
    sp2 = tunnelSpot(pts, cum, u8(1, 1, 1, 0, 0), 0.1)!;
  const bp = bridgeProfile(200, 500, 520, true, true)!,
    bt1 = bridgeProfile(140, 1054.1, 1059.8, true, false)!,
    bt2 = bridgeProfile(140, 1060, 1050, false, false)!;
  const deck = bridgeProfile(200, 500, 560, true, false)!(200),
    pts6: LngLat[] = [...pts, [7.005, 46]],
    cum6 = [...cum, 0.385],
    lvl6 = u8(0, 2, 2, 1, 1, 0);
  const ts6 = (km: number, lv = lvl6, c = cum6, gap?: number) => tunnelSpot(pts6, c, lv, km, gap);
  const vAl = [0, 100, 200, 300, 400, 500, 600],
    vGr = [980, 1150, 1150, 1150, 1150, 1150, 1150],
    vh = tunnelProfile(vAl, vGr, true, false, 1054);
  const vOut = tunnelProfile(
    [...vAl].reverse().map((s) => 600 - s),
    [...vGr].reverse(),
    false,
    true,
    null,
    1054,
  );
  const shH = tunnelProfile([0, 100, 200], [460, 460, 460], true, true, 500, 490),
    tl = tunnelLine(
      [
        [7, 46],
        [7.02, 46],
      ],
      false,
      false,
      () => 500,
      50,
    );
  const hump = tunnelLine(
    [
      [7, 46],
      [7.02, 46],
    ],
    false,
    false,
    (p) => 500 + 800 * Math.sin((Math.PI * (p[0] - 7)) / 0.02),
    50,
  );
  assert(
    nd.length === 8 &&
      nd[0] === 0 &&
      nd[7] === 136 &&
      nd.every((s, i) => !i || close(s - nd[i - 1], 136 / 7, 1e-9)) &&
      BD.nodesOf([0, 15], 20, 2).length === 3 &&
      BD.nodesOf([], 10).length === 0 &&
      nt.includes(20) &&
      nt.includes(80) &&
      nt.length === 11 &&
      half.length === 9 &&
      close(half[4][0], 8, 1e-9) &&
      close(half[4][1], 8, 1e-9) &&
      half.every(([u, z]) => close(Math.hypot(u - 8, z), 8, 1e-9)) &&
      half.every(([u], i) => !i || u > half[i - 1][0]) &&
      close(flat[4][1], 4, 1e-9) &&
      flat.every(([u, z]) => close(Math.hypot(u - 10, z - (4 - rad)), rad, 1e-9) && z >= -1e-9 && z <= 4 + 1e-9) &&
      close(top, 120 / 8 + BD.CABLE_LOW, 1e-9) &&
      close(BD.cableZ(40, 200, ts, top), top, 1e-9) &&
      close(BD.cableZ(100, 200, ts, top), BD.CABLE_LOW, 1e-9) &&
      close(BD.cableZ(0, 200, ts, top), 0, 1e-9) &&
      BD.cableZ(70, 200, ts, top) < BD.cableZ(50, 200, ts, top) &&
      BD.cableZ(20, 200, ts, top) < top / 2 &&
      close(BD.towerHeight('cable-stayed', 100, [50]), 20, 1e-9) &&
      BD.towerHeight('cable-stayed', 20, [10]) === 6 &&
      close(c1(0, 500), 500) &&
      close(c1(RAMP / 2, 500), 500 - DEPTH / 2) &&
      close(c1(1000, 500), 500 - DEPTH) &&
      close(c1(30, 500), 500 - (DEPTH * 30) / RAMP) &&
      mt.h(7000, mg(7000))! > 1150 &&
      mt.h(7000, mg(7000))! < 1225 &&
      mt.al.every((s, i) => mt.h(s, mt.gr[i])! <= mt.gr[i]! + 1e-6) &&
      cutM < 1200 + GRADE * 7000 + 1 &&
      cutM < mg(7000) - 1000 &&
      prof(2000, (s) => (s > 800 && s < 1200 ? 470 : 500)).h(1000, 470)! <= 470 - COVER &&
      oz < 512.5 - DEPTH + 1e-6 &&
      oz > 505 - DEPTH - 1 &&
      tunnelProfile([0, 100], [null, 0], true, true)(50, null) === null &&
      close(tunnelProfile([0, 100, 1000], [500, 480, 500], true, true)(0, 500), 500) &&
      al57.every((s, i) => h57(s, gr57[i])! <= 600 + 1e-6) &&
      performance.now() - t0 < 200 &&
      sp1.from === 0 &&
      sp1.to === 4 &&
      sp1.mouthA &&
      sp1.mouthB &&
      tunnelSpot(pts, cum, u8(0, 1, 1, 1, 0), 0) === null &&
      sp2.from === 0 &&
      !sp2.mouthA &&
      sp2.mouthB &&
      sp2.to === 3 &&
      close(bp(100), 510) &&
      close(bt1(140), 1054.1) &&
      close(bt2(0), 1050) &&
      bridgeProfile(140, null, 0, true, true) === null &&
      ts6(0.077)?.bridge &&
      ts6(0.308)?.from === 2 &&
      ts6(0.35)?.to === 5 &&
      ts6(0.2, u8(0, 2, 2, 0, 0, 0))?.bridge &&
      ts6(0.04)?.bridge &&
      [50, 150, 300].every((s) => vh(s, 1150)! > 1054 - DEPTH - GRADE * s - 1e-6) &&
      close(vOut(600, 980), 1054) &&
      vOut(550, 1150)! > 1054 - DEPTH - 1 &&
      ts6(0.015, u8(0, 1, 1, 2, 2, 0), [0, 0.005, 0.01, 0.015, 0.015, 0.025], 3)?.bridge === true &&
      close(shH(0, 460), 500) &&
      close(shH(200, 460), 490) &&
      tl.pts.length === Math.floor(G.distM([7, 46], [7.02, 46]) / 50) + 2 &&
      close(tl.z[0], 500) &&
      tl.z.every((v) => v != null && v <= 500 && v >= 500 - DEPTH - 1e-6) &&
      hump.z.every((v) => v != null && v <= 500 + 1e-6) &&
      Array.from({ length: 400 }, (_, i) => (i + 1) * 0.5).every(
        (s) => Math.abs(shH(s, 460)! - shH(s - 0.5, 460)!) < 0.5,
      ),
  );
  for (const gz of [460, 560]) {
    const { al, gr } = prof(2000, () => gz),
      h = tunnelProfile(al, gr, true, true, deck, null);
    assert(
      close(h(0, gz), deck) &&
        close(h(1000, gz), Math.min(deck + (gz - deck) * 0.5, gz) - DEPTH) &&
        h(1000, gz)! <= gz - COVER &&
        Array.from({ length: 20 }, (_, i) => i + 1).every((s) => Math.abs(h(s, gz)! - h(s - 1, gz)!) < 0.5),
    );
  }
  type V3 = [number, number, number];
  const mb = new MeshBuilder(),
    box3: V3[] = [
      [0, 0, 0],
      [10, 0, 0],
      [10, 10, -4],
      [0, 10, -4],
    ];
  const paths: [V3[], number][] = [
    [box3.slice(0, 3), KIND.walkArrow],
    [box3, KIND.walk],
    [box3, KIND.walkCasing],
    [
      [
        [5, 5, 2],
        [5, 5, 2],
      ],
      KIND.walkTread,
    ],
  ];
  for (const [pts3, k] of paths) mb.path(pts3, false, k as never);
  const mesh = mb.build(),
    n = mesh.lines.length / 13,
    ks = [...Array(n)].map((_, i) => mesh.lines[i * 13 + 12]);
  const portals = tunnelPortals(
    [
      [
        [0, 0],
        [500, 0],
      ],
      [
        [499, 0],
        [1000, 0],
      ],
      [
        [0, 100],
        [30, 100],
      ],
      [
        [0, 300],
        [400, 300],
      ],
    ],
    (q) => !(q[1] === 300 && q[0] > 300),
  );
  const sPts = sloped(
      [
        [0, 0],
        [19.5, 0],
        [20.5, 0],
        [40, 0],
      ],
      [0, 0, -5, -5],
    ),
    treads = stairTreads(sPts);
  const sAt = (x: number) => {
    const i = sPts.findIndex((p, k) => k > 0 && p[0] >= x),
      a = sPts[i - 1],
      b = sPts[i];
    return i < 0 ? sPts.at(-1)![2] : a[2] + (b[2] - a[2]) * ((x - a[0]) / (b[0] - a[0] || 1));
  };
  const lift = sloped(
      [
        [0, 0],
        [10, 0],
        [10, 0],
        [20, 0],
      ],
      [0, 0, -8, -8],
      (i) => i === 2,
    ),
    endS = sloped(
      [
        [0, 0],
        [40, 0],
        [40.02, 0],
      ],
      [-4, -4, 0],
    );
  assert(
    n === 8 &&
      ks.every((k, i) => !i || LINE_ORDER.indexOf(k as never) >= LINE_ORDER.indexOf(ks[i - 1] as never)) &&
      mesh.box.join() === '0,0,-4,10,10,0' &&
      new MeshBuilder().build().lines.length === 0 &&
      portals.length === 3 &&
      tunnelPortals(
        [
          [
            [0, 0],
            [120, 0],
          ],
        ],
        undefined,
        150,
      ).length === 0 &&
      tunnelPortals(
        [
          [
            [0, 0],
            [200, 0],
          ],
        ],
        undefined,
        150,
      ).length === 2 &&
      close(sAt(20), -2.5, 1e-6) &&
      sAt(15.8) === 0 &&
      sAt(24.2) === -5 &&
      treads.length === 6 &&
      treads.every((t) => close(t[3], 1, 1e-9) && close(t[4], 0, 1e-9)) &&
      stairTreads(lift).length === 0 &&
      lift.filter((p, i) => i && p[0] === lift[i - 1][0] && p[2] !== lift[i - 1][2]).length === 1 &&
      endS.at(-1)![2] === 0 &&
      close(endS.find((p, i) => i && p[2] === -4 && endS[i + 1]?.[2] > -4)![0], 40.02 - 6.6, 0.01),
  );
});

group('Compass, pinch-twist & geo/geom2d');
test('compass: W3C/iOS orientation, filter beam, declination, camera, GPS course, live listener', () => {
  const aNear = (a: number | null | undefined, b: number, tol = 0.5) => a != null && Math.abs(CM.angDiff(a, b)) <= tol;
  const w3c = (alpha: number, beta: number, gamma: number, absolute = true) => ({ alpha, beta, gamma, absolute });
  const cr = (e: Parameters<typeof CM.compassReading>[0], rot?: number) => CM.compassReading(e, rot);
  for (const [a, b, g, rot, want, tol = 0.5] of [
    [0, 0, 0, 0, 0],
    [90, 0, 0, 0, 270],
    [300, 0, 0, 0, 60],
    [0, 45, 0, 0, 0],
    [0, 90, 0, 0, 0],
    [0, 120, 0, 0, 0],
    [0, 0, 0, 90, 90],
    [0, 0, 0, 270, 270],
    [0, -10, 0, 0, 0],
    [0, -90, 0, 0, 180],
    [0, 0, 90, 270, 270],
    [0, 0, 30, 0, 0, 5],
    [0, 35, 20, 0, 0, 8],
  ] as [number, number, number, number, number, number?][])
    assert(aNear(cr(w3c(a, b, g), rot)?.deg, want, tol));
  const prev = Array.from({ length: 361 }, (_, i) => cr(w3c(30, i - 180, 0))?.deg ?? null);
  const ios = (h: number, acc: number) => ({
    alpha: 10,
    beta: 0,
    gamma: 0,
    webkitCompassHeading: h,
    webkitCompassAccuracy: acc,
  });
  const runF = (rs: [number, number | null][], f = new CM.CompassFilter()) => (
    rs.forEach(([deg, acc], i) => f.update({ deg, acc }, i * 50)), f
  );
  const rep = (n: number, fn: (i: number) => [number, number | null]) =>
    runF(Array.from({ length: n }, (_, i) => fn(i)));
  const steadyF = rep(200, () => [80, 8]),
    fp = runF([
      [0, 8],
      [0, 8],
    ]);
  fp.update({ deg: 180, acc: 8 }, 10000);
  const at26 = Date.UTC(2026, 10, 25),
    cam = (a: number, b: number, g: number) => CM.cameraReading({ alpha: a, beta: b, gamma: g, absolute: true });
  const cIos = (b: number, acc: number) =>
    CM.cameraReading({ alpha: 0, beta: b, gamma: 0, webkitCompassHeading: 100, webkitCompassAccuracy: acc }, 90);
  const east = (m: number): LngLat => [7.44 + m / (111320 * Math.cos((46.95 * Math.PI) / 180)), 46.95],
    north = (m: number): LngLat => [7.44, 46.95 + m / 110540];
  const need = { withinMs: 30000, maxAcc: 30, minM: 8, courseMinV: 1 };
  const fix = (ll: LngLat, acc: number, t: number, course: number | null = null, speed: number | null = null) => ({
    ll,
    acc,
    t,
    course,
    speed,
  });
  const walk = [fix(north(0), 5, 0), fix(north(6), 5, 4000)],
    co = (fs: ReturnType<typeof fix>[]) => CM.courseOf(fs, need)?.deg;
  assert(
    [
      w3c(0, 180, 0),
      w3c(0, -55, 0),
      w3c(0, 0, 0, false),
      { alpha: 0, beta: 0, gamma: 0 },
      { alpha: null, beta: null, gamma: null },
    ].every((e) => cr(e) == null) &&
      prev.every((d, i) => !i || d == null || prev[i - 1] == null || Math.abs(CM.angDiff(d, prev[i - 1]!)) <= 5) &&
      aNear(cr(w3c(0, -65, 0))?.deg, cr(w3c(0, -67, 0))!.deg, 2) &&
      aNear(cr(ios(100, 15))?.deg, 100) &&
      cr(ios(100, 15))!.acc === 15 &&
      aNear(cr(ios(300, 15), 90)?.deg, 30) &&
      cr(ios(0, -1)) == null &&
      CM.compassOff(ios(0, -1)) &&
      aNear(steadyF.deg, 80) &&
      Math.abs(steadyF.spread - CM.SPREAD_MIN) < 0.5 &&
      Math.abs(rep(200, () => [80, 45]).spread - 45) < 1 &&
      rep(200, () => [80, null]).spread > 20 &&
      rep(200, (i) => [80 + (i % 2 ? 35 : -35), 8]).spread > 40 &&
      aNear(rep(60, (i) => [i < 20 ? 350 : 10, 8]).deg, 10, 1) &&
      aNear(
        runF([
          [350, 8],
          [10, 8],
        ]).deg,
        355,
      ) &&
      aNear(fp.deg, 180) &&
      close(CM.swissDeclination(7.44, at26), 3.39, 0.1) &&
      close(CM.swissDeclination(6.14, at26), 3.08, 0.1) &&
      close(CM.swissDeclination(9.37, at26), 3.85, 0.1) &&
      close(CM.swissDeclination(7.44, Date.UTC(2029, 0, 1)), 3.66, 0.1) &&
      aNear(cam(0, 90, 0)?.deg, 0) &&
      aNear(cam(270, 90, 0)?.deg, 90) &&
      cam(0, 0, 0) == null &&
      CM.cameraReading({ alpha: 10, beta: 90, gamma: 0, absolute: false }) == null &&
      aNear(cam(0, 25, 0)?.deg, 0) &&
      cam(0, 25, 0)!.up! < -0.85 &&
      Math.abs(CM.angDiff(cr(w3c(0, 35, 20))!.deg, cam(0, 35, 20)!.deg)) > 10 &&
      aNear(cIos(80, 15)?.deg, 190) &&
      cIos(10, 15)!.acc === 60 &&
      cIos(80, -1) == null &&
      co(walk) == null &&
      aNear(co([...walk, fix(north(14), 5, 9000)]), 0) &&
      aNear(co([...walk, fix(north(14), 5, 11000, 270, 1.3)]), 270) &&
      aNear(co([fix(north(0), 80, 0, 90, 20)]), 90) &&
      co([fix(east(0), 40, 0), fix(east(50), 40, 5000)]) == null &&
      co([fix(east(0), 5, 0), fix(east(20), 5, 60000)]) == null &&
      aNear(co([fix(east(0), 80, 0, null, 0), fix(east(0), 5, 2000), fix(east(15), 5, 12000)]), 90) &&
      aNear(co([fix(east(0), 5, 0), fix(east(40), 5, 20000), fix([east(40)[0], north(15)[1]], 5, 30000)]), 0),
  );
  let fire: (e: object) => void = nothing;
  withGlobals(
    {
      DeviceOrientationEvent: function () {},
      document: { hidden: false, addEventListener: nothing },
      addEventListener: (t: string, fn: (e: object) => void) => {
        if (t === 'deviceorientationabsolute') fire = fn;
      },
      removeEventListener: nothing,
    },
    () => {
      const stop = CM.onCompass(nothing),
        ev = (alpha: number, beta: number) => ({
          type: 'deviceorientationabsolute',
          alpha,
          beta,
          gamma: 0,
          absolute: true,
        });
      const send = (a: number, b: number) => Array.from({ length: 5 }, () => fire(ev(a, b)));
      send(270, 90);
      const before = CM.cameraNow(true)!.deg;
      send(0, 25);
      assert(
        Math.abs(CM.angDiff(CM.cameraNow(true)!.deg, before)) < 0.01 &&
          Math.abs(CM.angDiff(CM.cameraNow()!.deg, before)) > 20,
      );
      stop();
    },
  );
});

test('pinch-twist, geo & geom2d', () => {
  const v = (len: number, deg: number): FingerVector => ({
    x: len * Math.cos((deg * Math.PI) / 180),
    y: len * Math.sin((deg * Math.PI) / 180),
  });
  const runT = (start: FingerVector, steps: FingerVector[], tw: Twist = { start, zoomed: false }) =>
    steps.findIndex((s) => twistStarts(tw, s));
  const path = (l0: number, l1: number, d1: number, n = 20) =>
    Array.from({ length: n }, (_, i) => v(l0 + ((l1 - l0) * (i + 1)) / n, (d1 * (i + 1)) / n));
  const t: Twist = { start: v(200, 0), zoomed: false },
    O: LngLat = [7.4474, 46.948],
    at = (e: number, n: number) => G.offset(O, e, n);
  const nearLL = (a: readonly number[], b: readonly number[], m = 0.01) => G.distM(a, b) <= m;
  const bx = G.boxAround(O, 1000),
    L: LngLat[] = [at(0, 0), at(100, 0), at(100, 0), at(100, 200)],
    cum = G.cumKm(L);
  const [bef, aft, cutAt] = G.splitAtKm(L, cum, 0.15),
    p1 = G.projectOnto(L, cum, at(110, 150))!,
    U: LngLat[] = [at(0, 0), at(100, 0), at(100, 20), at(0, 20)],
    cu = G.cumKm(U);
  const lf = G.localFrame(O),
    [fx, fy] = lf.toXY(at(120, -45)),
    sf = G.stationFrame([7.4391, 46.9488]).toXY([7.4401, 46.9498]);
  const sq: XY[] = [
      [0, 0],
      [10, 0],
      [10, 10],
      [0, 10],
    ],
    P = [
      [0, 0, 0],
      [10, 0, 1],
      [10, 10, 2],
    ],
    pc = cumLength(P),
    nl = nearestOnLine(P, pc, 12, 4)!;
  const g = new SegmentGrid(5);
  let visits = 0;
  g.addLine(
    [
      [0, 0],
      [20, 0],
    ],
    7,
  );
  g.add(0, 30, 20, 30, 8);
  g.inBox(-1, -1, 21, 1, () => void visits++);
  eq(
    [
      runT(v(200, 0), path(200, 500, 15)),
      runT(v(400, 0), path(400, 150, -18)),
      runT(v(200, 0), path(200, 600, 40)),
      runT(v(300, 0), [v(300, 10), v(300, 19.5)]),
      runT(v(300, 0), path(300, 310, 60)),
      runT(v(300, 0), [v(330, 5), v(345, 22)]),
      runT(v(60, 0), [{ x: 68, y: 26 }]),
      runT(v(100, 0), [v(114, 10), v(128, 19), v(128, 40), v(128, 60)]),
      runT(v(50, 0), [v(55, 12), v(120, 20), v(200, 50)]),
      runT(v(200, 0), [v(220, 15), v(300, 12), v(300, 0), v(300, -60)]),
    ],
    [-1, -1, -1, -1, Math.ceil(TWIST_DEG / 3) - 1, 1, -1, 2, 2, 3],
  );
  assert(
    close(turnDeg(v(100, 0), v(100, 30)), 30, 1e-9) &&
      close(turnDeg(v(100, 30), v(100, 0)), -30, 1e-9) &&
      close(Math.abs(turnDeg(v(100, 170), v(100, -170))), 20, 1e-9) &&
      close(needDeg(60), 47.75, 0.01) &&
      needDeg(300) === TWIST_DEG &&
      needDeg(10) === 90 &&
      !twistStarts(t, v(200 * 2 ** ZOOM_LOCK + 1, 3)) &&
      t.zoomed &&
      !twistStarts(t, v(260, 90)) &&
      !twistStarts({ start: { x: 0, y: 0 }, zoomed: false }, v(100, 45)) &&
      !twistStarts({ start: v(100, 0), zoomed: false }, { x: 0, y: 0 }) &&
      runT(v(120, 0), path(120, 130, -45)) >= 0 &&
      runT(v(60, 0), path(60, 64, 55)) >= 0 &&
      close(G.M_PER_DEG, 111194.93) &&
      close(G.distKm([0, 0], [0, 1]) * 1000, G.M_PER_DEG, 1e-6) &&
      close(G.distKm(O, [8.5402, 47.3782]), 95.47, 0.05) &&
      close(G.distM(O, at(300, 400)), 500) &&
      close(G.distM(O, at(800, -600)), G.distKm(O, at(800, -600)) * 1000) &&
      close(G.kxAt(60), G.M_PER_DEG / 2, 1e-6) &&
      close(G.distM([bx[0], O[1]], [bx[2], O[1]]), 2000) &&
      close(G.distM([O[0], bx[1]], [O[0], bx[3]]), 2000, 1e-6) &&
      [
        [0, 100, 0],
        [100, 0, 90],
        [0, -100, 180],
        [-100, 0, 270],
        [100, 100, 45],
        [0, 0, 0],
      ].every(([e, n, d]) => close(G.bearingDeg(O, at(e, n)), d, d === 45 ? 0.01 : 1e-9)) &&
      close(G.pathBearing([O, at(30, 0), at(30, 500)], false), G.bearingDeg(O, at(30, 10)), 0.05) &&
      close(G.pathBearing([O, at(10, 0)], false), 90, 1e-6) &&
      close(G.pathBearing([at(0, -100), O], true), 0, 1e-9) &&
      G.pathBearing([O], false) === null &&
      G.pathBearing([], true) === null &&
      G.pathBearing([O, O], false) === null &&
      G.pathBearing([O, at(0, 40), at(0, 40)], false) === 0 &&
      close(G.lengthKm(L), 0.3, 1e-6) &&
      G.segAt(cum, 0.05) === 1 &&
      G.segAt(cum, 0.2) === 3 &&
      G.segAt(cum, 9) === 3 &&
      nearLL(G.pointAtKm(L, cum, 0.05), at(50, 0)) &&
      nearLL(G.pointAtKm(L, cum, 0.2), at(100, 100)) &&
      nearLL(G.pointAtKm(L, cum, NaN), L[0]) &&
      nearLL(cutAt, at(100, 50)) &&
      bef.length === 4 &&
      aft.length === 2 &&
      close(G.projectOnSeg(at(50, 10), L[0], L[1]).d, 10, 1e-3) &&
      close(p1.d, 10, 1e-3) &&
      close(p1.km, 0.25, 1e-5) &&
      p1.i === 2 &&
      G.projectOnto(U, cu, at(50, 5))!.km < 0.1 &&
      G.projectOnto(U, cu, at(50, 5), 0.12)!.km > 0.12 &&
      G.projectOnto([], [], O) === null &&
      close(G.projectOnto([O], [0], at(3, 4))!.d, 5, 0.001) &&
      close(fx, 120, 1e-6) &&
      close(fy, -45, 1e-6) &&
      nearLL(lf.toLL(fx, fy), at(120, -45), 1e-6) &&
      close(sf[0], 111.32 * Math.cos((46.9488 * Math.PI) / 180), 1e-9) &&
      close(sf[1], 110.54, 1e-9) &&
      G.tileKey(O, 14) === '8530/5766' &&
      close(G.tileLng(8530, 14), 7.4267578125, 1e-9) &&
      close(G.mercY(G.tileLat(5766.5, 14)) * 2 ** 14, 5766.5, 1e-6) &&
      G.tileOf([200, 89], 3).join() === '7,0' &&
      G.tilesInBox([7.42, 46.94, 7.46, 46.96], 14).length === 6 &&
      close(G.metresPerPixel(0, 0), 40075016.686 / 512, 1e-6) &&
      close(G.metresPerPixel(60, 1), 40075016.686 / 2048, 1e-6) &&
      inRing(5, 5, sq) &&
      !inRing(15, 5, sq) &&
      inRing(5, 5, [...sq, sq[0]]) &&
      segDist(5, 3, 0, 0, 10, 0) === 3 &&
      segDist(-3, 4, 0, 0, 10, 0) === 5 &&
      segT(5, 3, 0, 0, 10, 0) === 0.5 &&
      lineDist(5, 12, sq) === 2 &&
      lineDist(0, 0, []) === Infinity &&
      pc.join() === '0,10,20' &&
      pointAtLength(P, pc, 15).join() === '10,5,1.5' &&
      nl.s === 14 &&
      nl.d === 2 &&
      nl.i === 1 &&
      nl.t === 0.4 &&
      visits === 1 &&
      g.closest(10, 2, 3) === 0 &&
      g.closest(10, 28, 3) === 1 &&
      g.closest(10, 15, 3) === -1 &&
      g.closest(10, 2, 3, 7) === -1 &&
      g.tags[g.closest(10, 28, 3, 7)] === 8 &&
      g.near(10, 1, 2, (i) => g.dist(i, 10, 1) < 2) &&
      g.seg(1).join() === '0,30,20,30' &&
      g.size === 2,
  );
});
test('projectOnto: the nearest point of every segment, the first of equals, not before `from`', () => {
  let seed = 5;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647,
    O: LngLat = [7.44, 46.95],
    clamp = (t: number, lo: number) => Math.max(lo, Math.min(1, t));
  const plain = (pts: LngLat[], cum: number[], p: LngLat, from: number) => {
    let best: { km: number; d: number; i: number } | null = null;
    const kx = G.kxAt(p[1]);
    for (let i = 0; i + 1 < pts.length; i++) {
      if (cum[i + 1] < from) continue;
      const [ax, ay] = [(pts[i][0] - p[0]) * kx, (pts[i][1] - p[1]) * G.M_PER_DEG],
        [dx, dy] = [(pts[i + 1][0] - pts[i][0]) * kx, (pts[i + 1][1] - pts[i][1]) * G.M_PER_DEG];
      const l2 = dx * dx + dy * dy,
        span = cum[i + 1] - cum[i],
        t = clamp(l2 ? -(ax * dx + ay * dy) / l2 : 0, from > cum[i] && span > 0 ? (from - cum[i]) / span : 0),
        d = Math.hypot(ax + dx * t, ay + dy * t);
      if (!best || d < best.d - 1e-9) best = { km: Math.max(from, cum[i] + t * span), d, i };
    }
    return best;
  };
  for (let n = 0; n < 2000; n++) {
    const way: LngLat[] = [O];
    for (let i = 0, k = 1 + Math.floor(rnd() * 150); i < k; i++)
      way.push(rnd() < 0.15 ? way.at(-1)! : G.offset(way.at(-1)!, (rnd() - 0.4) * 80, (rnd() - 0.5) * 80));
    if (n % 4 === 0) way.push(...way.slice().reverse()); // there and back: every point twice
    const cum = G.cumKm(way),
      p = G.offset(way[Math.floor(rnd() * way.length)], (rnd() - 0.5) * 100, (rnd() - 0.5) * 100),
      from = n % 3 ? cum.at(-1)! * rnd() * 1.1 : -Infinity;
    const want = plain(way, cum, p, from);
    eq([G.projectOnto(way, cum, p, from), G.projectOnto(way, cum, p, from, G.boxesOf(way))], [want, want]);
  }
  // Each piece nearer than the last by less than counts
  for (const step of [0.67e-9, 0.7e-9]) {
    const p: LngLat = [7.44, 46.95],
      creep = Array.from({ length: 1501 }, (_, i): LngLat => [p[0] + (1 + (1500 - i) * step) / G.kxAt(p[1]), p[1]]),
      cum = G.cumKm(creep);
    eq(G.projectOnto(creep, cum, p, undefined, G.boxesOf(creep)), G.projectOnto(creep, cum, p));
  }
});
finish('map_geometry');
