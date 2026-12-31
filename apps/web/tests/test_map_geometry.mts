// Bridge decks/shapes, tunnel depth, x-ray geometry, compass, pinch-twist, and geo/geom2d tests.
import fs from 'node:fs';
import { createRequire } from 'node:module';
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

test('bridge-shapes, tunnel-depth, and xray-geometry', () => {
  const { bridgeProfile, tunnelPortals, tunnelProfile, tunnelSpot } = XG,
    [COVER, DEPTH, GRADE, RAMP] = [8, 12, 0.04, 300];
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
  const shH = tunnelProfile([0, 100, 200], [460, 460, 460], true, true, 500, 490);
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
  assert(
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
      ).length === 2,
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
