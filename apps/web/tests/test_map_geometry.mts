// Bridge decks/shapes, tunnel depth, x-ray geometry, compass, pinch-twist, and geo/geom2d tests.
import fs from 'node:fs';
import { createRequire } from 'node:module';
import { loadRules } from '../src/rules.ts';
import * as CM from '../src/compass.ts';
import * as G from '../src/geo.ts';
import { TWIST_DEG, ZOOM_LOCK, needDeg, turnDeg, twistStarts, type FingerVector, type Twist } from '../src/geo.ts';
import { cumLength, inRing, lineDist, nearestOnLine, pointAtLength, segDist, segT, type XY } from '../src/geom2d.ts';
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
      nl.t === 0.4,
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
