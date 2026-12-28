// Live transit tests: ride detection, live vehicle glide/layout/roads/tunnels/MVT, GPS filter, vehicle picker, single-flight fetch, line colors & alight buzz.
import { create } from '@bufbuild/protobuf';
import { RIDE_DETECT, RIDE, passes, type RideCandidate, type RideFix, type RideSeen } from '../src/app/ride-detect.ts';
import {
  KANTE_LIVE,
  VehicleLayout,
  groupLines,
  legNow,
  lengthOf,
  lineMatches,
  lineQuery,
  makeOf,
  mergeAnswer,
  nearestVehicle,
  oneAtATime,
  repaintDue,
  tripPoint,
  type LayoutVehicle,
} from '../src/live.ts';
import { DrawnLines, MAX_TILES, layRoad, lineTiles, railTunnels, tileLines } from '../src/live-lines.ts';
import { GpsFilter, GPS_FILTER, speedOf } from '../src/gps-filter.ts';
import { categoryMode, colorsOf, contrast, lineColorOf, routeColors } from '../src/line-colors.ts';
import { LINE_COLOR_DATA } from '../src/line-color-data.ts';
import { BUZZ, buzzAtStop, buzzDue } from '../src/announce.ts';
import { distKm, tileKey, tileLat, tileLng } from '../src/geo.ts';
import {
  Basis,
  HOP_PRECISION,
  LiveState,
  Mode,
  PositionState,
  coord,
  encodePath,
  pathOf,
  type Line,
  type StopCall,
  type Vehicle,
} from '../src/kante-api.ts';
import { LineSchema, OnwardSchema, StopCallSchema, VehicleSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  C,
  assert,
  check,
  eq,
  finish,
  group,
  motion,
  near,
  nothing,
  onward,
  test,
  testAsync,
  tick,
  way,
  withGlobals,
} from './test-util.mts';

const distM = (a: LngLat, b: LngLat) => distKm(a, b) * 1000,
  same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const BERN = 'Städtische Verkehrsbetriebe Bern',
  ZURICH = 'Verkehrsbetriebe Zürich',
  BVB = 'Basler Verkehrsbetriebe',
  BLT = 'Baselland Transport';
const GLATTAL = 'Verkehrsbetriebe Glattal',
  SBB = 'Schweizerische Bundesbahnen SBB';

group('Ride detection');
test('vehicleTimeAt, stillness, off-plan rides, planned/ambiguous rides, confirm, loops, and rank', () => {
  const {
    decide,
    confirm,
    motion: rideMotion,
    recentFixes,
    vehicleTimeAt,
    match,
    rank,
    snapshot,
    paceOf,
    vehicleKmAt,
  } = RIDE_DETECT;
  const LAT = 46.95,
    LON = 7.4,
    DX = 1 / (111.32 * Math.cos((LAT * Math.PI) / 180)),
    DY = 1 / 110.54;
  const east = (km: number, nKm = 0): LngLat => [LON + km * DX, LAT + nKm * DY];
  let seed = 7;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5;
  const jitter = (p: LngLat, m: number): LngLat => [
    p[0] + ((rnd() * 2 * m) / 1000) * DX,
    p[1] + ((rnd() * 2 * m) / 1000) * DY,
  ];
  const T0 = 1_800_000_000,
    STOP_KM = 0.5,
    SPEED = 8,
    DWELL = 20,
    N_STOPS = 9,
    hopS = (STOP_KM * 1000) / SPEED,
    PL = { planned: true };
  const trip = (
    key: string,
    line: string,
    dep0: number,
    o: { planned?: boolean; way?: (km: number) => LngLat; live?: boolean } = {},
  ): RideCandidate => {
    const w = o.way || ((km: number) => east(km));
    const path = Array.from({ length: ((N_STOPS - 1) * STOP_KM * 1000) / 50 + 1 }, (_, i) => w((i * 50) / 1000));
    const stops = Array.from({ length: N_STOPS }, (_, k) =>
      ((arr) => ({ seq: k + 1, km: k * STOP_KM, arr: k ? arr : null, dep: k < N_STOPS - 1 ? arr + DWELL : null }))(
        dep0 + k * (hopS + DWELL) - DWELL,
      ),
    );
    return { key, line, path, stops, planned: o.planned, live: o.live !== false };
  };
  const kmAt = (c: RideCandidate, t: number): number => {
    for (let k = 0; k < c.stops.length; k++) {
      const dep = c.stops[k].dep,
        nx = c.stops[k + 1];
      if (dep == null || t <= dep) return c.stops[k].km;
      if (nx && t < nx.arr!) return c.stops[k].km + ((nx.km - c.stops[k].km) * (t - dep)) / (nx.arr! - dep);
    }
    return c.stops.at(-1)!.km;
  };
  const track = (t0: number, t1: number, pos: (t: number) => LngLat, noise = 6, acc = 12, every = 2): RideFix[] =>
    Array.from({ length: Math.floor((t1 - t0) / every) + 1 }, (_, i) => ({
      ll: jitter(pos(t0 + i * every), noise),
      t: (t0 + i * every) * 1000,
      acc,
    }));
  const onTrip =
    (c: RideCandidate, w = (km: number) => east(km)) =>
    (t: number) =>
      w(kmAt(c, t));
  const shift = (c: RideCandidate, dt: number, live = c.live) => ({
    ...c,
    live,
    stops: c.stops.map((s) => ({ ...s, arr: s.arr && s.arr + dt, dep: s.dep && s.dep + dt })),
  });
  const dec = (fs: RideFix[], cs: RideCandidate[], t: number) => decide(fs, cs, t * 1000),
    dk = (fs: RideFix[], cs: RideCandidate[], t: number) => dec(fs, cs, t).kind;
  const rnk = (fs: RideFix[], cs: RideCandidate[], t: number, dest?: LngLat) => rank(fs, cs, t * 1000, dest);
  const rk0 = (fs: RideFix[], cs: RideCandidate[], t: number, dest?: LngLat) =>
    rnk(fs, cs, t, dest).ranked[0]?.cand.key;
  const baseTrip = trip('a', 'B 12', T0),
    at0 = vehicleTimeAt(baseTrip.stops, 0),
    mid = vehicleTimeAt(baseTrip.stops, 0.25),
    at1 = vehicleTimeAt(baseTrip.stops, 0.5);
  const bus0 = trip('b', 'B 12', T0),
    plan0 = trip('p', 'B 12', T0 + 480, PL),
    waiting = track(T0 - 30, T0 + 90, () => east(0, 0.01), 15, 20, 1);
  const tunnel = [...track(T0, T0 + 20, onTrip(bus0)), ...track(T0 + 140, T0 + 160, onTrip(bus0))];
  const other = trip('other|2026-11-27', 'B 10', T0),
    planned = trip('plan|2026-11-27', 'B 12', T0 + 480, PL),
    now = T0 + 100;
  const earlier = trip('early|2026-11-27', 'B 12', T0),
    d1 = dec(track(T0 - 20, now, onTrip(other)), [other, planned], now);
  const de = dec(track(T0 - 20, now, onTrip(earlier)), [earlier, planned], now),
    p0 = trip('plan', 'B 12', T0, PL);
  const fxPlan = track(T0 - 20, now, onTrip(p0)),
    da = dec(fxPlan, [trip('d', 'B 10', T0 - 15), p0], now);
  const plan80 = trip('p80', 'B 12', T0 + 60, PL),
    run = trip('run', 'B 12', T0),
    ride80 = track(T0 - 20, now, onTrip(run));
  const loose = dec(ride80, [plan80], now),
    d80 = dec(ride80, [plan80, run], now),
    r1 = trip('r1', 'B 10', T0),
    r2 = trip('r2', 'B 10', T0 + 20);
  const turn = (km: number): LngLat => (km <= 1.5 ? east(km) : east(1.5, km - 1.5)),
    ten = trip('ten', 'B 10', T0);
  const tw1 = trip('tw1', 'B 21', T0 + 25, { way: turn }),
    pDiv = trip('plan', 'B 12', T0 + 600, PL),
    posTurn = onTrip(tw1, turn);
  const dAfter = dec(track(T0 + 5, T0 + 325, posTurn), [ten, tw1, pDiv], T0 + 325);
  assert(
    at0?.[0] === T0 &&
      at0[1] === T0 &&
      Math.abs(mid![0] - (T0 + hopS / 2)) < 1e-6 &&
      at1?.[0] === T0 + hopS &&
      at1[1] === T0 + hopS + DWELL &&
      vehicleTimeAt(baseTrip.stops, 5) === null &&
      dk(waiting, [bus0, plan0], T0 + 90) === 'still' &&
      dk(
        waiting.map((f, i) => (i === 60 ? { ...f, ll: east(0.4) } : f)),
        [bus0, plan0],
        T0 + 90,
      ) === 'still' &&
      dk(
        track(T0, T0 + 120, (t) => east((t - T0) * 0.0014), 5),
        [bus0, plan0],
        T0 + 120,
      ) === 'still' &&
      dk(
        track(T0, T0 + 90, (t) => east((t - T0) * 0.004), 5),
        [bus0, plan0],
        T0 + 90,
      ) === 'still' &&
      recentFixes(tunnel, (T0 + 160) * 1000)[0].t === (T0 + 140) * 1000 &&
      dk(tunnel, [bus0, plan0], T0 + 160) === 'still' &&
      rideMotion(recentFixes(track(T0 + 10, T0 + 100, onTrip(bus0)), (T0 + 160) * 1000), (T0 + 160) * 1000) === null &&
      d1.kind === 'ride' &&
      d1.cand.key === 'other|2026-11-27' &&
      d1.match.boardSeq === 1 &&
      d1.match.lastSeq === 2 &&
      d1.match.nextSeq === 3 &&
      d1.match.score < 15 &&
      dk(
        track(T0 + 40, now + 60, (t) => east(kmAt(other, t - 10))),
        [shift(other, 80), planned],
        now + 60,
      ) === 'ride' &&
      de.kind === 'ride' &&
      de.cand.key === 'early|2026-11-27' &&
      dk(track(T0 - 20, now, onTrip(other)), [trip('x', 'B 10', T0 + 300), planned], now) === 'none' &&
      dk(
        track(T0, T0 + 100, (t) => east(3 - (t - T0) * 0.008)),
        [trip('y', 'B 10', T0)],
        T0 + 100,
      ) === 'none' &&
      dk(
        track(T0 - 20, now, (t) => east(kmAt(other, t), 0.3)),
        [other, planned],
        now,
      ) === 'none' &&
      dk(fxPlan, [p0], now) === 'planned' &&
      dk(fxPlan, [p0, trip('c', 'B 10', T0 + 20)], now) === 'planned' &&
      (da.kind === 'planned' || da.kind === 'unsure') &&
      loose.kind === 'planned' &&
      loose.score >= RIDE.rivalS &&
      d80.kind === 'ride' &&
      d80.cand.key === 'run' &&
      dk(
        track(T0 - 20, now, (t) => east(kmAt(r1, t + 10))),
        [r1, r2, trip('p2', 'B 12', T0 + 600, PL)],
        now,
      ) === 'unsure' &&
      dk(track(T0 + 5, T0 + 165, posTurn), [ten, tw1, pDiv], T0 + 165) === 'unsure' &&
      dAfter.kind === 'ride' &&
      dAfter.cand.key === 'tw1',
  );

  const oC = trip('o', 'B 10', T0),
    pC = trip('p', 'B 12', T0 + 480, PL),
    fxC = track(T0 - 20, T0 + 160, onTrip(oC));
  const atC = (t: number) =>
    dec(
      fxC.filter((f) => f.t <= t * 1000),
      [oC, pC],
      t,
    );
  let seen: RideSeen | null = null,
    sure = false;
  for (const [dt, want] of [
    [100, false],
    [100, false],
    [108, false],
    [120, true],
  ] as const) {
    ({ seen, sure } = confirm(seen, atC(T0 + dt), (T0 + dt) * 1000));
    eq(sure, want, `confirm +${dt}`);
  }
  const reset = confirm(seen, { kind: 'unsure' }, (T0 + 130) * 1000),
    wBus = trip('w', 'B 10', T0 + 60),
    pW = trip('p', 'B 12', T0 + 600, PL);
  const whole = trip('same|2026-11-27', 'B 12', T0),
    slice = { ...whole, planned: true, stops: whole.stops.slice(0, 3), path: whole.path.filter((_, i) => i <= 20) };
  const walkPos = (t: number) => (t < T0 + 60 ? east(0, 0.084 - (t - T0) * 0.0014) : east(kmAt(wBus, t)));
  const past = T0 + 3 * (hopS + DWELL) + 40,
    dWalk = dec(track(T0 + 41, T0 + 160, walkPos), [wBus, pW], T0 + 160);
  const dPast = dec(track(past - 100, past, onTrip(whole)), [slice, whole], past),
    loop = (km: number): LngLat => (km <= 1 ? east(km) : east(2 - km, 0.02));
  const cLoop = trip('loop', 'B 31', T0, { way: loop }),
    tLoop = T0 + 4 * (hopS + DWELL) - DWELL + 5;
  const mLoop = match(
    recentFixes(track(tLoop, tLoop + 90, onTrip(cLoop, loop), 4, 10), (tLoop + 90) * 1000),
    cLoop,
    (tLoop + 90) * 1000,
  );
  const sameSt = (km: number): LngLat => (km <= 2 ? east(km) : east(4 - km)),
    sc = trip('same', 'B 32', T0, { way: sameSt }),
    tSame = T0 + 5 * (hopS + DWELL);
  const mSame = match(
    recentFixes(track(tSame, tSame + 100, onTrip(sc, sameSt), 4, 10), (tSame + 100) * 1000),
    sc,
    (tSame + 100) * 1000,
  );
  const waitBus = trip('wait', 'B 10', T0 + 70),
    waitPos = (t: number) => (t < T0 + 70 ? east(0, 0.005) : east(kmAt(waitBus, t)));
  const dWait = dec(track(T0, T0 + 145, waitPos, 12, 15), [waitBus, pW], T0 + 145);
  const longDwell = vehicleTimeAt(
    [
      { seq: 1, km: 0, arr: null, dep: T0 },
      { seq: 2, km: 2, arr: T0 + 120, dep: T0 + 420 },
      { seq: 3, km: 4, arr: T0 + 540, dep: null },
    ],
    1.985,
  );
  const spur = track(T0, T0 + 90, (t) => east((t - T0) * 0.004 + Math.max(0, Math.min(10, t - T0 - 40)) * 0.003), 5);
  const rTen = rnk(track(T0 - 20, now, onTrip(ten)), [trip('later', 'B 21', T0 + 180), ten], now);
  const rBunch = rnk(
      track(T0 - 20, now, (t) => east(kmAt(r1, t + 10))),
      [r1, r2],
      now,
    ),
    tram = trip('tram', 'T 9', T0);
  const at3 = T0 + 2 * (hopS + DWELL) - 10,
    fix = (ll: LngLat, t = at3, acc = 15, ex: Partial<RideFix> = {}): RideFix => ({ ll, t: t * 1000, acc, ...ex });
  const one: RideFix[] = [fix(jitter(east(1.0), 5))],
    rs = rnk(one, [tram, trip('far', 'T 9', T0 + 900)], at3);
  const back = trip('back', 'T 9', at3 - 6 * (hopS + DWELL) + 10, { way: (km) => east(4 - km) });
  const rh = rnk([fix(east(0.94), at3 - 10, 10), fix(east(1.0), at3, 10)], [back, tram], at3),
    west2: RideFix[] = [fix(east(1.06), at3 - 10, 10), fix(east(1.0), at3, 10)];
  const toEast = rnk(one, [back, tram], at3, east(5)),
    offWay: RideFix[] = [fix(east(1.0, 0.35), at3, 150)],
    northCand = trip('north', 'B 30', T0, { way: (km) => east(km, 0.35) });
  const hereKm = kmAt(ten, now),
    starters = [20, 21, 22].map((dt, k) =>
      trip(`start${k}`, `B ${30 + k}`, now + dt, { way: (km) => east(hereKm + km) }),
    );
  const rm = rnk(track(T0 + 10, now, onTrip(ten)), [...starters, shift(ten, 80, false)], now),
    rNear = rnk([fix(east(1.0, 0.35))], [tram, northCand], at3);
  const tenTr = track(T0 - 20, now, onTrip(ten)),
    pace60 = (p: (t: number) => LngLat) => paceOf(track(T0, T0 + 60, p, 3, 8, 5), (T0 + 60) * 1000);
  assert(
    !reset.sure &&
      reset.seen === null &&
      !confirm({ key: 'o', at: (T0 - 200) * 1000, n: 1 }, atC(T0 + 100), (T0 + 100) * 1000).sure &&
      dWalk.kind === 'ride' &&
      dWalk.cand.key === 'w' &&
      dk(track(T0 - 20, T0 + 100, onTrip(whole)), [slice, whole], T0 + 100) === 'planned' &&
      dPast.kind === 'ride' &&
      dPast.cand.key === 'same|2026-11-27' &&
      dk(spur, [trip('s', 'B 10', T0)], T0 + 90) === 'still' &&
      mLoop &&
      mLoop.km > 2 &&
      mSame &&
      mSame.km > 2.5 &&
      mSame.score < 15 &&
      dWait.kind === 'ride' &&
      dWait.cand.key === 'wait' &&
      dWait.match.boardSeq === 1 &&
      longDwell?.[0] === T0 + 120 &&
      longDwell[1] === T0 + 420 &&
      rTen.moving &&
      rTen.sure &&
      rTen.ranked[0].cand.key === 'ten' &&
      rTen.ranked[0].track &&
      rTen.ranked[0].match.lastSeq === 2 &&
      rTen.ranked[0].match.nextSeq === 3 &&
      !rBunch.sure &&
      rBunch.ranked.length === 2 &&
      !rs.moving &&
      !rs.sure &&
      rs.ranked.length === 1 &&
      rs.ranked[0].cand.key === 'tram' &&
      !rs.ranked[0].track &&
      rs.ranked[0].match.lastSeq === 3 &&
      rs.ranked[0].match.nextSeq === 4 &&
      rs.ranked[0].distM! < 30 &&
      rnk(one, [tram, back], at3).ranked.length === 2 &&
      !rnk(one, [tram, back], at3).sure &&
      rh.ranked[0]?.cand.key === 'tram' &&
      rh.ranked[0].turn! < 10 &&
      rh.ranked[1]?.cand.key === 'back' &&
      rh.ranked[1].turn! > 170 &&
      rk0(west2, [tram, back], at3, east(5)) === 'back' &&
      toEast.ranked[0]?.cand.key === 'tram' &&
      toEast.ranked[0].toward === true &&
      toEast.ranked[1]?.toward === false &&
      rk0(one, [tram, back], at3, east(-3)) === 'back' &&
      rk0([fix(jitter(east(1.0), 5), at3, 15, { course: 270, speed: 8 })], [tram, back], at3, east(5)) === 'back' &&
      rnk(one, [back, tram], at3, east(1.2)).ranked[0]?.toward === true &&
      snapshot(offWay, tram, at3 * 1000) === null &&
      rk0(offWay, [tram], at3) === 'tram' &&
      rNear.ranked.map((x) => x.cand.key).join(',') === 'north,tram' &&
      snapshot([fix(east(1.0, 0.3))], tram, at3 * 1000) === null &&
      snapshot(one, tram, (at3 + 60) * 1000) === null &&
      rk0([fix(east(1.3), at3 - 10, 500), ...one], [tram], at3) === 'tram' &&
      rm.ranked[0]?.cand.key === 'ten' &&
      rm.ranked[0].track &&
      !rm.sure &&
      pace60((t) => east(0.2 + 0.0013 * (t - T0))) === 'walk' &&
      pace60(() => east(0.2)) === 'still' &&
      rnk(tenTr, [ten], now).pace === 'vehicle' &&
      vehicleKmAt(ten.stops, T0 - 60) === 0 &&
      Math.abs(vehicleKmAt(ten.stops, T0 + hopS / 2)! - 0.25) < 1e-9 &&
      vehicleKmAt(ten.stops, T0 + hopS + 5) === 0.5 &&
      vehicleKmAt(ten.stops, T0 + 8 * (hopS + DWELL) + 600) === null &&
      rnk(tenTr, [trip('x', 'B 10', T0 + 600)], now).ranked.length === 0,
  );
  // Planned rides matched on their own, the others later: decided as all at once
  for (const [fs, plan, others, t] of [
    [ride80, [plan80], [run], now],
    [fxPlan, [p0], [trip('c', 'B 10', T0 + 20)], now],
    [track(T0 - 20, now, onTrip(whole)), [slice], [whole], now],
    [fxC, [pC], [oC], T0 + 160],
  ] as const) {
    const ms = t * 1000,
      win = recentFixes(fs, ms),
      { fitsOf, choose } = RIDE_DETECT;
    eq(
      [choose(fitsOf(win, [...plan], ms)), choose([...fitsOf(win, [...plan], ms), ...fitsOf(win, [...others], ms)])],
      [decide(fs, [...plan], ms), decide(fs, [...plan, ...others], ms)],
    );
  }
  // Beside the end of a way, as far as it may be, is still on it
  const kms = ten.path.map((_, i) => i * 0.05);
  for (const p of [east(-0.0395), east(2, 0.0395), east(4.0395)])
    eq([passes(ten.path, kms, p, 40).length, passes(ten.path, kms, p, 35).length], [1, 0]);
  eq(
    ['planned', 'none'],
    [0.0395, 0.045].map((n) =>
      dk(
        track(T0 - 20, now, (t) => east(kmAt(p0, t), n), 0, 10),
        [p0],
        now,
      ),
    ),
  );
  // Out and back past the middle of pieces 31 and 96: two passes, though nothing between (blocks 1 and 2) is measured
  const out = Array.from({ length: 129 }, (_, i) => east(6.4 - Math.abs(64 - i) * 0.1)),
    outKm = out.map((_, i) => i * 0.1);
  eq(
    passes(out, outKm, east(3.15), 40).map((x) => Math.round(x.km * 100) / 100),
    [3.15, 9.65],
  );
});

group('Live vehicles: glide, layout, roads & vector tiles');
test('glide, hopPointAt, wayShare, line refiner, and bodyAt', () => {
  const { glide, hopFrac, hopPointAt, decodePolyline, showVehicle, wayShare, setLineRefiner, bodyAt } = KANTE_LIVE;
  for (const [start, initTarget, steps, tol] of [
    [0.3, 0.5, 500, 0.002],
    [0.5, 0.4, 375, 0.003],
  ] as const) {
    let f: number = start,
      target: number = initTarget,
      maxStep = 0,
      back = false;
    for (let i = 0; i < steps; i++) {
      const next = glide(f, target, 0.01, 0.08);
      [maxStep, back, f, target] = [
        Math.max(maxStep, (next - f) / 0.08),
        back || next < f - 1e-12,
        next,
        target + 0.01 * 0.08,
      ];
    }
    assert(!back && maxStep <= 0.02 + 1e-9 && Math.abs(f - target) < tol, `glide ${start}->${initTarget}`);
  }
  let km = 1.0;
  for (let t = 0; t < 15; t += 0.05) km = glide(km, 1.2, 0, 0.05, 0.5);
  eq([glide(0.1, 0.9, 0.01, 0.08), glide(null, 0.4, 0.01, 0.08), glide(0.8, 0.1, 0.01, 0.016)], [0.9, 0.4, 0.8]);
  near(km, 1.2, 0.002);
  const A: LngLat = [7.44, 46.94],
    B: LngLat = [7.45465, 46.94],
    CC: LngLat = [7.45465, 46.95];
  let s = showVehicle(null, { from: C(A), to: C(B), dep: 0, arr: 100, nextSeq: 2, frac: 0.92, t: 92 }, 92, 0),
    worst = 0;
  const bc = { from: C(B), to: C(CC), dep: 100, arr: 200, nextSeq: 3, frac: 0.07, t: 107 };
  for (let ms = 80; ms <= 20000; ms += 80) {
    const next = showVehicle(s, bc, 107 + ms / 1000, ms);
    [worst, s] = [Math.max(worst, distM(s.ll, next.ll)), next];
  }
  const atA = {
    from: C(A),
    to: C(A),
    dep: 130,
    arr: 0,
    nextSeq: 1,
    point: C(A),
    onward: onward({ nextSeq: 2, to: C(B), dep: 100, arr: 200 }),
  };
  let w = showVehicle(null, atA, 110, 0),
    back = 0;
  const shownOut = w.ll,
    late = { ...atA, dep: 140, onward: onward({ ...atA.onward, dep: 140, arr: 240 }) };
  for (let ms = 80; ms <= 5000; ms += 80)
    back = Math.max(back, distM(shownOut, A) - distM((w = showVehicle(w, late, 110 + ms / 1000, ms)).ll, A));
  const hop = { from: C(A), to: C(B), dep: 0, arr: 100, nextSeq: 2, frac: 0.3, t: 30 };
  const s1 = showVehicle(null, hop, 30, 0),
    s2 = showVehicle(s1, { ...hop, arr: 160, frac: 0.25, t: 40 }, 30.08, 80);
  const enc = '_~n}G_cll@?qzAo}@?',
    pts = decodePolyline(enc),
    v = { from: C(pts[0]), to: C(pts[2]), dep: 1000, arr: 1100, way: way(enc), frac: 0.25, t: 1000 };
  const mid = hopPointAt(v, 0.5),
    q = hopPointAt({ ...v, way: way('_~n}Gq~nl@o}@?', { span: [0.5, 1] }) }, 0.75),
    mot = motion(1.2, 1.2, 9.62, 500);
  const rawCum = (ps: LngLat[]) =>
    ps.map((_, k) => ps.slice(1, k + 1).reduce((acc, p, j) => acc + distKm(ps[j], p), 0));
  const base = { from: C([0, 0]), to: C([1, 1]), dep: 0, arr: 100, way: way(enc) };
  try {
    setLineRefiner((ps) => ({ pts: ps.map(([x, y]) => [x, y + 0.00001] as LngLat), cum: rawCum(ps), complete: true }));
    const tramP = hopPointAt({ ...base, line: { mode: Mode.TRAM } }, 0.25),
      busP = hopPointAt({ ...base, line: { mode: Mode.BUS } }, 0.25);
    near(busP[1] - tramP[1], 0.00001, 1e-9);
    setLineRefiner((ps) => ({
      pts: ps.map(([x, y], k) => [x, y + 0.0001 * k] as LngLat),
      cum: rawCum(ps),
      complete: true,
    }));
    near(hopPointAt({ ...base, line: { mode: Mode.BUS } }, 0.25)[0], tramP[0], 1e-9);
  } finally {
    setLineRefiner(null);
  }
  const polyLen = (ps: LngLat[]) => ps.slice(1).reduce((acc, p, k) => acc + distM(ps[k], p), 0);
  const tramV = { from: C(A), to: C(CC), dep: 0, arr: 100, way: way(enc), line: { mode: Mode.TRAM } },
    bMid = bodyAt(tramV, 0.5, 40)!,
    b0 = bodyAt(tramV, 0, 40)!;
  const st = {
    from: C(A),
    to: C(A),
    dep: 0,
    arr: 0,
    point: C(A),
    line: { mode: Mode.TRAM },
    onward: onward({ nextSeq: 2, to: C(CC), dep: 10, arr: 100, way: way(enc) }),
  };
  assert(
    worst < 2 &&
      distKm(shownOut, A) > 0.05 &&
      back < 0.5 &&
      distM(s1.ll, s2.ll) < 3 &&
      pts.length === 3 &&
      Math.abs(pts[1][0] - pts[0][0] - 0.01465) < 1e-6 &&
      Math.abs(mid[0] - pts[1][0]) < 2e-4 &&
      Math.abs(mid[1] - pts[1][1]) < 2e-4 &&
      Math.abs(hopFrac(v, 1025) - 0.5) < 1e-9 &&
      Math.abs(q[1] - (pts[1][1] + pts[2][1]) / 2) < 2e-4 &&
      Math.abs(wayShare(mot, 60, 5 / 60) * 500 - 15) < 0.1 &&
      Math.abs(wayShare(mot, 60, 0.5) - 0.5) < 0.01 &&
      Math.abs(wayShare(mot, 60, 1) - 1) < 1e-6 &&
      wayShare(mot, 60, 0) === 0 &&
      wayShare(null, 60, 0.3) === 0.3 &&
      Math.abs(polyLen(bMid) - 40) < 0.5 &&
      bMid.length === 3 &&
      Math.abs(polyLen(b0) - 40) < 0.5 &&
      b0[0][0] < 7.44 &&
      Math.abs(polyLen(bodyAt(st, 0, 40)!) - 40) < 0.5 &&
      bodyAt({ ...st, onward: undefined }, 0, 40) === null,
  );
});

test('VehicleLayout tram makes, stop bars, queueing, road snapping, tunnels & MVT tiles', () => {
  const { showVehicle, bodyAt } = KANTE_LIVE,
    O: LngLat = [7.44, 46.95],
    KX = 111320 * Math.cos((O[1] * Math.PI) / 180),
    KY = 110540;
  const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY],
    we = (pts: LngLat[]) => way(encodePath(pts, HOP_PRECISION));
  for (const [operator, name, count, length] of [
    [BVB, '3', 7, 42.86],
    [BVB, '15', 5, 31.63],
    [BERN, '6', 7, 42.5],
    [BERN, '9', 7, 41.45],
    [ZURICH, '10', 5, 36],
    [ZURICH, '11', 7, 42.86],
    ['Transports Publics Genevois', '14', 6, 44],
    [BLT, '10', 6, 44.89],
    [BLT, '19', 7, 44.18],
    ['Other', '15', 5, 41],
  ] as const)
    assert(
      ((m) => m.parts.length === count && Math.abs(lengthOf(m) - length) < 0.001)(
        makeOf({ mode: Mode.TRAM, operator, name }),
      ),
    );
  try {
    for (const dir of [-1, 1]) {
      const A = at(-80 * dir, 0),
        B = at(0, 0),
        D = at(0, 80 * dir),
        ba = (v: Parameters<typeof bodyAt>[0], f: number, p?: Parameters<typeof bodyAt>[3]) => bodyAt(v, f, 42, p);
      const inbound = { from: C(A), to: C(B), dep: 0, arr: 60, way: we([A, B]), line: { mode: Mode.TRAM } };
      const outward = { from: C(B), to: C(D), dep: 75, arr: 135, way: we([B, D]), nextSeq: 3 };
      const onOut = onward({ nextSeq: 3, to: outward.to, dep: 75, arr: 135, way: outward.way }),
        dwell = { ...inbound, from: C(B), to: C(B), way: undefined, onward: onOut };
      const bodies = [
        ba({ ...inbound, onward: onOut }, 1),
        ba(dwell, 0, inbound),
        ba({ ...outward, line: inbound.line }, 0, inbound),
      ];
      const end = ba({ ...dwell, onward: undefined }, 0, inbound)!;
      assert(
        bodies.every((b) => b && distM(b[0], bodies[0]![0]) < 0.1 && distM(b.at(-1)!, bodies[0]!.at(-1)!) < 0.1) &&
          Math.abs(distM(end[0], B) - 21) < 1 &&
          Math.abs(distM(end.at(-1)!, B) - 21) < 1,
      );
      KANTE_LIVE.setTramMarks((p) => (distM(p, B) < 1 ? B : null));
      const halt = ba(dwell, 0, inbound)!,
        marked = [
          ba({ ...inbound, onward: onOut }, 1)!,
          halt,
          ba({ ...outward, line: inbound.line }, 0, inbound)!,
          ba({ ...dwell, onward: undefined }, 0, inbound)!,
        ];
      assert(marked.every((b) => distM(b.at(-1)!, B) < 1 && distM(b[0], halt[0]) < 1));
      KANTE_LIVE.setTramMarks(() => at(0, 12));
      eq(KANTE_LIVE.stopInset(dwell, 0, 42), 0);
      KANTE_LIVE.setTramMarks(null);
    }
    for (const missed of ['inbound', 'outbound']) {
      const A = at(-200, 0),
        B = at(0, 0),
        D = at(200, 0),
        off = at(3.79, 0),
        layout = new VehicleLayout<LayoutVehicle>();
      const rec = {
        tripId: 'bar',
        t: 0,
        serviceDate: 'd',
        line: { mode: Mode.TRAM, operator: 'BVB', name: '3' },
        from: C(A),
        to: C(B),
        dep: 0,
        arr: 60,
        nextSeq: 1,
        way: we([A, missed === 'inbound' ? off : B]),
        onward: onward({ to: C(D), nextSeq: 2, dep: 70, arr: 130, way: we([missed === 'outbound' ? off : B, D]) }),
      };
      KANTE_LIVE.setTramMarks((p) => (p === B ? B : null));
      let prev = -Infinity,
        forward = true,
        maxStep = 0;
      for (let ms = 58000; ms <= 75000; ms += 50) {
        layout.step([rec], ms / 1000, ms);
        const cars = layout.place([rec], ms, () => true)[0].cars!,
          mid = (cars[0][0][0] + cars.at(-1)![1][0]) / 2;
        if (Number.isFinite(prev)) maxStep = Math.max(maxStep, (mid - prev) * KX);
        [forward, prev] = [forward && mid >= prev - 0.05 / KX, mid];
      }
      assert(forward && maxStep < 1, `${missed} off bar`);
      KANTE_LIVE.setTramMarks(null);
    }
    const A = at(0, 0),
      B = at(500, 0),
      D = at(1000, 0),
      onBD = onward({ nextSeq: 3, to: C(D), dep: 90, arr: 150, way: we([B, D]) });
    const ab = { from: C(A), to: C(B), dep: 0, arr: 60, nextSeq: 2, frac: 0.9, t: 54, way: we([A, B]), onward: onBD };
    let s = showVehicle(null, ab, 61, 0),
      back = 0,
      last = s.ll;
    assert(distM(s.ll, B) < 1.5, 'stands at stop past arrival');
    for (let ms = 16; ms < 3000; ms += 16) {
      s = showVehicle(s, { ...ab, frac: 0.99, t: 59.4 }, 61 + ms / 1000 - 0.8, ms);
      [back, last] = [distM(B, last) < distM(B, s.ll) ? Math.max(back, distM(last, s.ll)) : back, s.ll];
    }
    let w = showVehicle(
        null,
        { from: C(B), to: C(D), dep: 90, arr: 150, nextSeq: 3, frac: 0.2, t: 102, way: we([B, D]) },
        102,
        0,
      ),
      wBack = 0,
      wLast = w.ll;
    const shownAt = w.ll;
    for (let ms = 16; ms < 12000; ms += 16) {
      w = showVehicle(w, { ...ab, frac: 0.5, t: 103, dep: 70, arr: 130 }, 103 + ms / 1000, ms);
      [wBack, wLast] = [distM(w.ll, D) > distM(wLast, D) + 1e-6 ? Math.max(wBack, distM(w.ll, wLast)) : wBack, w.ll];
    }
    const S = at(0, 0),
      N = at(400, 0),
      P = at(-400, 0),
      line = { mode: Mode.TRAM, name: '9', category: 'T' };
    const lv = (tripId: string, dep: number, o: Partial<LayoutVehicle> = {}): LayoutVehicle => ({
      tripId,
      serviceDate: 'd',
      line,
      t: 0,
      from: C(S),
      to: C(S),
      dep,
      arr: 0,
      nextSeq: 5,
      point: C(S),
      onward: onward({ nextSeq: 6, to: C(N), dep, arr: dep + 60, way: we([S, N]) }),
      ...o,
    });
    KANTE_LIVE.setTramMarks((p) => (distM(p, S) < 1 ? S : null));
    const first = lv('a', 200),
      second = (tt: number) =>
        lv('b', 0, {
          t: tt,
          from: C(P),
          arr: 60,
          point: undefined,
          frac: tt / 60,
          way: we([P, S]),
          onward: onward({ nextSeq: 6, to: C(N), dep: 300, arr: 360, way: we([S, N]) }),
        });
    const L = new VehicleLayout<LayoutVehicle>(),
      L3 = new VehicleLayout<LayoutVehicle>();
    let lastFront: LngLat | null = null,
      qBack = 0,
      gap = Infinity;
    for (let ms = 0; ms < 70000; ms += 50) {
      const tt = ms / 1000,
        list = [first, second(Math.min(60, tt))];
      L.step(list, tt, ms);
      const placed = L.place(list, ms, () => true),
        front = placed.find((x) => x.k === 'b|d')!.cars!.at(-1)![1];
      if (lastFront && front[0] < lastFront[0]) qBack = Math.max(qBack, distM(front, lastFront));
      [lastFront, gap] = [
        front,
        tt > 50 ? Math.min(gap, (placed.find((x) => x.k === 'a|d')!.cars![0][0][0] - front[0]) * KX) : gap,
      ];
    }
    const list3 = (['x', 'y', 'z'] as const).map((k, i) => lv(k, (i + 1) * 30, { behind: we([P, S]) }));
    L3.step(list3, 0, 0);
    const pl3 = L3.place(list3, 0, () => true);
    const xs = ['x', 'y', 'z']
      .map((k) => ((c) => (c[0][0][0] + c.at(-1)![1][0]) / 2)(pl3.find((x) => x.k === k + '|d')!.cars!))
      .sort((a, b) => b - a);
    const merged = mergeAnswer(mergeAnswer([], [second(10), { ...second(10), tripId: 'c' }]), [
      second(10),
    ]) as (LayoutVehicle & { missed?: number })[];
    assert(
      back < 0.01 &&
        wBack === 0 &&
        (w.v || 0) === 0 &&
        distM(w.ll, shownAt) <= (500 / 60) ** 2 / 4 + 1 &&
        qBack < 0.01 &&
        gap > 0 &&
        (xs[0] - xs[1]) * KX > 39.5 &&
        (xs[1] - xs[2]) * KX > 39.5 &&
        merged.length === 2 &&
        merged[1].missed === 1 &&
        mergeAnswer(mergeAnswer(merged, [second(10)]), [second(10)]).length === 1,
      'braking, queue & mergeAnswer',
    );
  } finally {
    KANTE_LIVE.setTramMarks(null);
  }
  const rd = (cls: string, pts: LngLat[], tunnel = false, bridge = false) => ({
    cls,
    tunnel,
    bridge,
    oneway: false,
    pts,
  });
  const lines = new DrawnLines(),
    rails = new DrawnLines(),
    roads = new DrawnLines(),
    short = new DrawnLines();
  lines.add('t', [rd('secondary', [at(-50, 2), at(200, 2), at(200, 200)]), rd('minor', [at(-50, -9), at(300, -9)])]);
  const raw = [at(0, 0), at(198, 0), at(198, 150)],
    laid = layRoad(raw, lines),
    E = at(198, 150),
    bus = { mode: Mode.BUS, name: '12', category: 'B' };
  const arrBus = { from: C(at(0, 0)), to: C(E), dep: 0, arr: 60, nextSeq: 9, frac: 1, t: 60, way: we(raw), line: bus };
  const b1 = bodyAt(arrBus, 1, 18)!,
    b2 = bodyAt({ from: C(E), to: C(E), dep: 60, arr: 60, nextSeq: 9, point: C(E), line: bus }, 0, 18, arrBus)!;
  const piece = (from: number, to: number, t = false, b = false) => rd('rail', [at(from, 1), at(to, 1)], t, b);
  rails.add('t', [piece(-50, 200), piece(200, 400, false, true), piece(400, 600), piece(600, 850, true)]);
  roads.add('t', [rd('secondary', [at(-50, 2), at(300, 2)], false, true)]);
  short.add('t', [piece(-50, 100), piece(100, 120, false, true), piece(120, 250)]);
  const rt = railTunnels([at(0, 0), at(800, 0)], rails),
    s2 = railTunnels([at(0, 0), at(200, 0)], short);
  const lvl = (r: typeof rt, a: number, b: number) =>
    [...r.tunnel].filter((_, k) => r.cum[k] * 1000 > a && r.cum[k] * 1000 < b);
  const vi = (v: number, out: number[]): number[] =>
    v >= 0x80 ? (out.push((v & 0x7f) | 0x80), vi(Math.floor(v / 128), out)) : (out.push(v), out);
  const fld = (f: number, w: number, out: number[]) => vi((f << 3) | w, out);
  const lf = (f: number, body: number[], out: number[]) => (
    fld(f, 2, out), vi(body.length, out), out.push(...body), out
  );
  const zz = (n: number) => (n << 1) ^ (n >> 31),
    geom: number[] = [],
    feat: number[] = [],
    val: number[] = [],
    layer: number[] = [],
    bytes: number[] = [];
  for (const v of [(1 << 3) | 1, zz(100), zz(100), (1 << 3) | 2, zz(100), zz(4096)]) vi(v, geom);
  lf(4, geom, vi(2, fld(3, 0, lf(2, [0, 0], feat))));
  lf(1, [...Buffer.from('rail')], val);
  lf(
    3,
    vi(
      4096,
      fld(
        5,
        0,
        lf(4, val, lf(3, [...Buffer.from('class')], lf(2, feat, lf(1, [...Buffer.from('transportation')], layer)))),
      ),
    ),
    bytes,
  );
  const mvt = new Uint8Array(bytes),
    ls = tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['rail']));
  const whole = tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['rail']), false);
  assert(
    laid.pts.slice(3, 30).every((p) => (p[1] - O[1]) * KY > 0.9 && (p[1] - O[1]) * KY < 1.1) &&
      Math.abs(laid.cum.at(-1)! * 1000 - 348) < 1 &&
      laid.complete === false &&
      laid.pts.slice(1).every((p, k) => Math.abs(distM(laid.pts[k], p) - (laid.cum[k + 1] - laid.cum[k]) * 1000) < 2) &&
      distM(b1.at(-1)!, E) < 0.6 &&
      distM(b2.at(-1)!, b1.at(-1)!) < 0.6 &&
      distM(layRoad([at(0, 500), at(100, 500)], lines).pts[0], at(0, 500)) < 0.01 &&
      lvl(rt, 220, 380).every((x) => x === 2) &&
      lvl(rt, 0, 180).every((x) => x === 0) &&
      lvl(rt, 420, 580).every((x) => x === 0) &&
      lvl(rt, 620, 780).every((x) => x === 1) &&
      layRoad([at(0, 0), at(200, 0)], roads).tunnel!.every((x) => x === 2) &&
      lvl(s2, 102, 118).every((x) => x === 2) &&
      ls.length === 1 &&
      ls[0].cls === 'rail' &&
      ls[0].pts.length === 2 &&
      distM(ls[0].pts[0], ls[0].pts[1]) < distM(whole[0].pts[0], whole[0].pts[1]) - 30 &&
      tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['primary'])).length === 0,
  );
});

test('the road and rail tiles held: what is in view stays, small pans change nothing, long ones stay bounded', () => {
  const state = new Map<string, number>(),
    M = 1 / 1700; // about a metre, in tiles
  const view = (x: number, y: number, w: number, hh: number) =>
    Array.from({ length: w }, (_, i) =>
      Array.from({ length: hh }, (_, j) => `${Math.floor(x - w / 2 + 0.5) + i}/${Math.floor(y - hh / 2 + 0.5) + j}`),
    ).flat();
  const see = (x: number, y: number, w: number, hh: number) => {
    const tiles = view(x, y, w, hh),
      had = tiles.filter((t) => state.get(t) === Infinity),
      r = lineTiles(tiles, [tileLng(x, 14), tileLat(y, 14)], state, 0);
    if (r.keep) for (const k of state.keys()) if (!r.keep.includes(k)) state.delete(k);
    for (const t of r.ask) state.set(t, Infinity);
    return { ...r, tiles, had };
  };
  for (let n = 0; n < 60; n++) {
    const { tiles, had, keep } = see(8530.5 + n * 0.7, 5766.5 + n * 0.3, 4, 5);
    assert(
      tiles.every((t) => state.has(t)) && state.size <= MAX_TILES && (!keep || had.every((t) => keep.includes(t))),
      `pan ${n}: every tile in view is held`,
    );
  }
  state.clear();
  const [x, y] = [8530.5, 5766.5],
    first = see(x, y, 5, 6);
  assert(
    first.ask.length === MAX_TILES &&
      !first.keep &&
      first.ask[0] === tileKey([tileLng(x, 14), tileLat(y, 14)], 14) &&
      !first.ask.includes('8528/5763'),
    'too many: nearest first',
  );
  for (const [dx, dy] of [
    [0, 0],
    [1, 0],
    [-1, 0],
    [0, 1],
    [0, -1],
    [1, 1],
    [-1, -1],
  ]) {
    const r = see(x + dx * M, y + dy * M, 5, 6);
    assert(!r.ask.length && !r.keep, `1 m pan ${dx},${dy} asks for nothing`);
  }
  const moved = see(x + 1, y, 5, 6);
  assert(
    moved.keep!.length + moved.ask.length === MAX_TILES && moved.keep!.length > 15 && state.size === MAX_TILES,
    'a tile further: most are kept',
  );
  const busy = new Map(view(x, y, 4, 6).map((t, i) => [t, i ? Infinity : -1])),
    next = lineTiles(view(x + 1, y, 4, 6), [tileLng(x + 1, 14), tileLat(y, 14)], busy, 0);
  assert(
    next.keep!.length + next.ask.length === MAX_TILES && next.keep!.every((t) => busy.get(t) === Infinity),
    'those on their way are asked for again',
  );
  const failed = new Map([['8530/5766', 1000]]),
    one = (now: number) => lineTiles(['8530/5766'], [tileLng(x, 14), tileLat(y, 14)], failed, now).ask.length;
  assert(one(20999) === 0 && one(21000) === 1, 'a failed tile is asked for again after 20 s');

  const rail = (lat: number) => [
      {
        cls: 'rail',
        tunnel: true,
        bridge: false,
        oneway: false,
        pts: [
          [7.4, lat],
          [7.402, lat],
        ] as LngLat[],
      },
    ],
    all = new DrawnLines();
  all.add('a', rail(46.95));
  all.add('b', rail(46.96));
  const kept = all.only(['b', 'c']),
    under = (lat: number, d = kept) => d.tunnelAt([7.401, lat], [7.4, lat], [7.402, lat]);
  assert(
    kept.size === 1 && [...kept.tiles.keys()].join() === 'b' && under(46.96) && !under(46.95) && under(46.95, all),
    'only() keeps the lines of the tiles named',
  );
});

test('how often the vehicles are drawn: every frame while it shows, less often when it does not', () => {
  const fps = (hz: number, view: Partial<Parameters<typeof repaintDue>[1]>) => {
    let last = 0,
      n = 0;
    const gaps = new Set<number>();
    for (let i = 1; i <= hz * 10; i++) {
      const t = (i * 1000) / hz + (i % 3) - 1; // frames come up to a millisecond early or late
      if (repaintDue(t - last, { free: false, pxPerS: 0, tilted: false, ...view }) && ++n)
        [last] = [t, gaps.add(i - Math.round((last * hz) / 1000))];
    }
    return { fps: n / 10, even: gaps.size === 1 };
  };
  for (const hz of [60, 120]) {
    const all = [{ free: true }, { pxPerS: 25 }, { pxPerS: 100 }, { pxPerS: 10, tilted: true }].map((v) => fps(hz, v)),
      slow = fps(hz, { pxPerS: 10 });
    assert(
      all.every((r) => r.fps === hz),
      `${hz} Hz: every frame with the map moving, one followed, a fast one, or tilted`,
    );
    assert(slow.fps === 20 && slow.even, `${hz} Hz: evenly 20 a second for slow ones (${slow.fps})`);
    for (const v of [{}, { pxPerS: 3 }, { tilted: true }])
      near(fps(hz, v).fps, 4, 0.11, `${hz} Hz: 4 a second with none in view or barely moving`);
  }
  // Below the full rate, a step is never more than a pixel.
  for (let pxPerS = 0; pxPerS <= 60; pxPerS++)
    assert(
      [250, 50].every((ms) => pxPerS * ms <= 1000 || repaintDue(ms - 17, { free: false, pxPerS, tilted: false })),
      `${pxPerS} px/s`,
    );
});

group('GPS filter');
test('precise pass-through, coarse smoothing, turning, train speed, outliers & gaps', () => {
  const O: LngLat = [7.4405, 46.9485],
    KX = 111195 * Math.cos((O[1] * Math.PI) / 180),
    KY = 111195,
    at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
  const off = (p: LngLat, e: number, n: number) => Math.hypot((p[0] - O[0]) * KX - e, (p[1] - O[1]) * KY - n);
  let seed = 11;
  const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5;
  const up = (f: GpsFilter, e: number, n: number, acc: number, s: number, speed?: number) =>
    f.update({ ll: at(e, n), acc, t: s * 1000, ...(speed != null ? { speed } : {}) });
  const feed = (f: GpsFilter, xs: [number, number, number, number, number?][]) => xs.map((x) => up(f, ...x));
  const [f1, f2, f3, f4, f5, f6, f7, g, h, kF] = Array.from({ length: 10 }, () => new GpsFilter());
  const r1 = Array.from({ length: 20 }, (_, k) => {
      const ll = at(k * 1.4 + rnd() * 6, rnd() * 6),
        r = f1.update({ ll, acc: 8, t: k * 1000 });
      return r.raw && r.taken && r.ll === ll && r.acc === 8;
    }),
    jump = up(f1, 800, 0, 10, 20);
  let worstCoarse = 0,
    minAcc = Infinity,
    rawSum = 0,
    keptSum = 0,
    floorOk = true,
    wWalk = 0,
    wTrain = 0,
    sNoSpd = 0,
    rNoSpd = 0;
  for (let k = 0; k <= 120; k++) {
    if (k < 60) {
      const c = k % 2 === 1,
        r = up(f2, c ? 100 * Math.sin(k) : rnd() * 8, c ? 100 * Math.cos(k) : rnd() * 8, c ? 150 : 10, k);
      if (c) [worstCoarse, minAcc] = [Math.max(worstCoarse, off(r.ll, 0, 0)), Math.min(minAcc, r.acc)];
    }
    if (k < 90) {
      const e = rnd() * 120,
        n = rnd() * 120,
        r = up(f3, e, n, 70, k, 0);
      if (k > 10) [rawSum, keptSum] = [rawSum + Math.hypot(e, n), keptSum + off(r.ll, 0, 0)];
      floorOk &&= r.acc >= GPS_FILTER.MIN_M && r.acc <= 70 + 1e-9;
    }
    if (k <= 100) {
      const [e, n] = k <= 60 ? [1.4 * k, 0] : [84, 1.4 * (k - 60)],
        r = up(f4, e + rnd() * 50, n + rnd() * 50, 40, k, 1.4);
      if (k > 5) wWalk = Math.max(wWalk, off(r.ll, e, n));
    }
    const r = up(f5, 30 * k + rnd() * 80, rnd() * 80, 60, k, 30),
      e = 15 * k + rnd() * 120,
      n = rnd() * 120,
      r2 = up(f6, e, n, 100, k);
    if (k > 10) wTrain = Math.max(wTrain, off(r.ll, 30 * k, 0));
    if (k > 15) [sNoSpd, rNoSpd] = [sNoSpd + off(r2.ll, 15 * k, 0), rNoSpd + Math.hypot(e - 15 * k, n)];
  }
  for (let k = 0; k < 10; k++) up(f7, rnd() * 6, rnd() * 6, 8, k);
  const [stray, back, , two] = feed(f7, [
    [900, 0, 100, 10],
    [5, 0, 100, 11],
    [900, 0, 100, 12],
    [905, 10, 100, 14.5],
  ]);
  const [, , g2, g3] = feed(g, [
      [0, 0, 8, 0],
      [3000, 0, 900, 1],
      [3010, 0, 900, 3.5],
      [3020, 0, 900, 5],
    ]),
    [, later] = feed(h, [
      [0, 0, 8, 0],
      [4000, 0, 100, 40],
    ]);
  for (let s = 0; s <= 20; s++) up(kF, 30 * s, 0, 10, s, 30);
  const kEnd = feed(kF, [
    [1000, 60, 10, 60],
    [1000, 60, 10, 64],
    [1000, 60, 10, 68],
    [1000, 60, 10, 72],
    [1000, -60, 40, 85],
  ]).at(-1)!;
  assert(
    r1.every(Boolean) &&
      jump.raw &&
      off(jump.ll, 800, 0) < 0.01 &&
      worstCoarse < 15 &&
      minAcc < 30 &&
      keptSum < rawSum / 2 &&
      floorOk &&
      wWalk < 40 &&
      wTrain < 55 &&
      sNoSpd < 1.5 * rNoSpd &&
      !stray.taken &&
      off(stray.ll, 0, 0) < 10 &&
      back.taken &&
      two.taken &&
      off(two.ll, 905, 10) < 1 &&
      !g2.taken &&
      g3.taken &&
      later.taken &&
      later.raw &&
      off(kEnd.ll, 1000, 0) < 25,
    'GPS filter suite',
  );
});
test('speed from few fixes: two milliseconds apart are not a speed', () => {
  const at = (t: number, east: number, acc: number) => ({ ll: [7.4405 + east / 75900, 46.9485] as LngLat, acc, t });
  const close = [at(0, 0, 10), at(1000, 0, 30), at(1010, 40, 5)];
  assert(speedOf(close)! < 30, `standing: ${speedOf(close)} m/s`);
  eq(speedOf([at(0, 0, 5), at(10, 40, 5)]), null);
  assert(Math.abs(speedOf([at(0, 0, 5), at(2000, 50, 5)])! - 20) < 0.1, 'two fixes 2 s apart');
  const f = new GpsFilter();
  close.forEach((x) => f.update(x));
  assert(!f.update(at(3000, 340, 50)).taken, 'coarse outlier left out');
});

group('Vehicle picker');
test('lineQuery, lineMatches, groupLines, nearestVehicle, tripPoint & legNow', () => {
  for (const [text, w] of [
    ['9', [null, '', '9']],
    ['Tram 9', ['tram', '', '9']],
    ['tram9', ['tram', '', '9']],
    ['Bus 12', ['bus', '', '12']],
    ['bus12', ['bus', '', '12']],
    ['S1', [null, 's', '1']],
    ['s 1', [null, 's', '1']],
    ['IC 8', [null, 'ic', '8']],
    ['IC8', [null, 'ic', '8']],
    ['T9', ['tram', '', '9']],
    ['Linie 10', [null, '', '10']],
    ['linie10', [null, '', '10']],
    ['N1', [null, 'n', '1']],
    ['Bus N1', ['bus', 'n', '1']],
    ['S-Bahn 3', ['rail', '', '3']],
    ['Tram 09', ['tram', '', '9']],
    ['Kramgasse 9', null],
    ['3011', null],
    ['Bern', null],
    ['Bahnhofstrasse 12', null],
    ['', null],
  ] as [string, [string | null, string, string] | null][])
    assert(same(lineQuery(text), w && { mode: w[0], cat: w[1], num: w[2] }), `lineQuery("${text}")`);
  const L = (name: string, category: string, mode: Mode, operator = 'X'): Line =>
    create(LineSchema, { name, category, mode, operator });
  const tram9 = L('9', 'T', Mode.TRAM),
    bus9 = L('9', 'B', Mode.BUS),
    s9 = L('S9', 'S', Mode.RAIL),
    ic8 = L('IC8', 'IC', Mode.RAIL);
  const s1 = L('S1', 'S', Mode.RAIL),
    n1 = L('N1', 'B', Mode.BUS),
    bus12 = L('12', 'B', Mode.BUS),
    ir9 = L('IR9', 'IR', Mode.RAIL),
    q = (t: string) => lineQuery(t)!;
  for (const [t, l, ok] of [
    ['9', tram9, true],
    ['9', bus9, true],
    ['9', s9, false],
    ['9', ir9, false],
    ['Tram 9', tram9, true],
    ['Tram 9', bus9, false],
    ['Bus 12', bus12, true],
    ['Tram 12', bus12, false],
    ['S1', s1, true],
    ['S1', s9, false],
    ['IC 8', ic8, true],
    ['ic8', ic8, true],
    ['IR 8', ic8, false],
    ['N1', n1, true],
    ['1', n1, false],
    ['1', L('N1', 'N', Mode.BUS), false],
    ['Zug 9', s9, true],
  ] as [string, Line, boolean][])
    eq(lineMatches(q(t), l), ok, `${t}/${l.name}`);
  const V = (
    line: Line,
    pos: LngLat,
    headsign: string,
    to: LngLat = pos,
    tripId = Math.random().toString(36),
  ): Vehicle =>
    Object.assign(
      create(VehicleSchema, {
        tripId,
        serviceDate: '2026-11-27',
        headsign,
        from: coord(pos),
        to: coord(to),
        dep: 0,
        arr: 0,
        nextStop: '',
        nextSeq: 2,
        live: LiveState.OBSERVED,
        frac: 0,
        basis: Basis.FORECAST,
        liveInfo: { state: LiveState.OBSERVED },
        point: coord(pos),
      }),
      { line },
    );
  const here: LngLat = [7.44, 46.95],
    bern9a = V(tram9, [7.445, 46.95], 'Wabern'),
    bus9v = V(bus9, [7.441, 46.951], 'Bümpliz');
  const vList = [
    bern9a,
    V(tram9, [7.46, 46.95], 'Wankdorf'),
    V(tram9, [7.43, 46.94], 'Wabern'),
    V(L('9', 'T', Mode.TRAM, 'VBZ'), [8.54, 47.37], 'Triemli'),
    bus9v,
    V(s9, here, 'Biel'),
  ];
  const groups = groupLines(q('9'), vList, here),
    away = V(tram9, [7.442, 46.95], 'Wabern', [7.45, 46.95]),
    coming = V(tram9, [7.43, 46.95], 'Wankdorf', [7.435, 46.95]);
  const nv = (vs: Vehicle[], pref = true) => nearestVehicle(vs, here, pref),
    pick2 = nv([away, coming], false);
  const standing = Object.assign(
    create(VehicleSchema, {
      ...V(tram9, [7.436, 46.95], 'Wankdorf'),
      onward: create(OnwardSchema, { nextSeq: 3, to: coord([7.438, 46.95]), dep: 0, arr: 0 }),
    }),
    { line: tram9 },
  );
  const call = (seq: number, lon: number): StopCall =>
    create(StopCallSchema, { seq, quay: { pos: coord([lon, 46.95]) } });
  const trip = {
    calls: [call(1, 7.4), call(2, 7.41), call(3, 7.42)],
    path: pathOf([
      [7.4, 46.95],
      [7.405, 46.96],
      [7.41, 46.95],
      [7.42, 46.95],
    ]),
    pathAt: [0, 2, 3],
  };
  const nearLL = (a: LngLat | null, b: LngLat) => !!a && Math.abs(a[0] - b[0]) < 1e-6 && Math.abs(a[1] - b[1]) < 1e-6;
  const tp = (
    state: PositionState,
    seq: number,
    frac = 0,
    nextSeq?: number,
    t: { calls: StopCall[]; path?: string; pathAt?: number[] } = trip,
  ) => tripPoint(t, { state, seq, frac, nextSeq });
  tp(PositionState.AT, 2)![0] = 0;
  const alt = {
    ...trip,
    path: pathOf([
      [7.5, 46.9],
      [7.6, 46.9],
    ]),
    pathAt: [0, 1, 1],
  };
  assert(
    groups.length === 3 &&
      groups[0].line === bus9 &&
      groups[1].line === tram9 &&
      same(groups[1].headsigns, ['Wabern', 'Wankdorf']) &&
      groups[1].vehicles[0] === bern9a &&
      groups[1].vehicles.length === 3 &&
      nv([away, coming])?.v === coming &&
      nv([away, coming])?.coming &&
      pick2?.v === away &&
      !pick2.coming &&
      nv([]) === null &&
      nv([away, standing])?.v === standing &&
      nearLL(tp(PositionState.AT, 2), [7.41, 46.95]) &&
      nearLL(tp(PositionState.BETWEEN, 1, 0.5, 2), [7.405, 46.96]) &&
      nearLL(tp(PositionState.BETWEEN, 2, 0.25, 3, { calls: trip.calls }), [7.4125, 46.95]) &&
      tp(PositionState.BEFORE_START, 1) === null &&
      tripPoint(trip, null) === null &&
      nearLL(tp(PositionState.AT, 2, 0, undefined, alt), [7.6, 46.9]) &&
      legNow([null, 2000, 5000], 1000) === 0 &&
      legNow([null, 2000, 5000], 3000) === 1 &&
      legNow([null, 2000, 5000], 6000) === 2 &&
      legNow([null, null], 9e9) === 0,
  );
});

group('Single-flight box fetch');
await testAsync('pan queueing, duplicate poll skip, superseding, drop, and error recovery', async () => {
  type Op = ['f', string, number] | ['r', number] | ['a'] | ['eq', string];
  const runSeq = async (ops: Op[]) => {
    let req = 1,
      open = 0,
      most = 0;
    const started: string[] = [],
      waiting: (() => void)[] = [];
    const fetch = oneAtATime(
      async (box: string) => {
        [started.push(box), (most = Math.max(most, ++open))];
        await new Promise<void>((r) => waiting.push(r));
        open--;
      },
      (id) => id === req,
    );
    for (const op of ops) {
      if (op[0] === 'a') await (waiting.shift()?.(), tick().then(() => tick()));
      else op[0] === 'f' ? fetch(op[1], op[2]) : op[0] === 'r' ? (req = op[1]) : eq(started.join(), op[1]);
    }
    return { started: started.join(), most };
  };
  const [r1, r2, r3, r4] = await Promise.all([
    runSeq([['f', 'A', 1], ['r', 2], ['f', 'B', 2], ['eq', 'A'], ['a'], ['eq', 'A,B'], ['a']]),
    runSeq([['f', 'A', 1], ['f', 'A', 1], ['a']]),
    runSeq([['f', 'A', 1], ['r', 2], ['f', 'B', 2], ['r', 3], ['f', 'C', 3], ['a'], ['a']]),
    runSeq([['f', 'A', 1], ['f', 'B', 2], ['r', 5], ['a'], ['eq', 'A'], ['f', 'D', 5], ['a']]),
  ]);
  let n = 0,
    fail!: (e: Error) => void;
  const fErr = oneAtATime(
      async (box: string) => {
        if ((n++, box === 'A')) throw new Error('down');
      },
      () => true,
    ),
    seen: string[] = [];
  await fErr('A', 1)
    .catch(nothing)
    .then(() => fErr('B', 2));
  const fErr2 = oneAtATime(
    async (box: string) => {
      if ((seen.push(box), box === 'A'))
        await new Promise((_, no) => {
          fail = no;
        });
    },
    () => true,
  );
  const a = fErr2('A', 1).catch(nothing);
  fErr2('B', 2);
  fail(new Error('down'));
  await a.then(() => tick());
  eq([r1.most, r2.started, r3.started, r4.started, n, seen.join()], [1, 'A', 'A,C', 'A,D', 2, 'A,B']);
});

group('Line colors, category modes & alight buzz');
test('line colors, contrast invariants, categoryMode & buzz', () => {
  const hue = (hex: string) => {
    const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
    if (Math.max(r, g, b) - Math.min(r, g, b) < 30)
      return Math.max(r, g, b) < 90 ? 'black' : Math.min(r, g, b) > 200 ? 'white' : 'grey';
    return r > 200 && g > 150 && b < 110
      ? 'yellow'
      : r > 180 && g < 90 && b < 90
        ? 'red'
        : b > 150 && r < 80
          ? 'blue'
          : r > 180 && b > 100 && g < 150
            ? 'pink'
            : 'other';
  };
  const lc = (op: string | null, ls: string[], d: 'plain' | 'sbb' = 'plain', to?: string) => lineColorOf(op, ls, d, to);
  const tram = (op: string, n: string) => lc(op, ['T' + n, n]),
    bus = (op: string, n: string) => lc(op, ['B' + n, n]);
  const s3 = (to?: string) => lc(SBB, ['S3', '3'], 'plain', to),
    plain = lc('Nobody AG', ['B1', '1']),
    sbb = lc(SBB, [], 'sbb');
  for (const [op, n, h] of [
    [BERN, '9', 'yellow'],
    [BERN, '6', 'blue'],
    [BERN, '7', 'red'],
    [BERN, '8', 'pink'],
    [ZURICH, '10', 'pink'],
    [ZURICH, '7', 'black'],
    [ZURICH, '13', 'yellow'],
  ] as const)
    eq(hue(tram(op, n).bg), h);
  for (const n of '2 3 4 5 6 7 8 9 10 11 12 13 14 15 17'.split(' ')) {
    const cur = tram(n === '12' ? GLATTAL : ZURICH, n);
    assert(cur !== tram('', n) && cur === tram(ZURICH + ' INFO+', n), `Zürich tram ${n}`);
  }
  const six = tram(ZURICH, '6'),
    NIGHT = '#16191E',
    all = new Set<string>();
  let places = 0;
  for (const op of Object.values(LINE_COLOR_DATA))
    for (const v of Object.values(op))
      for (const line of v.split('|')) {
        const [colour, to] = line.split('@');
        all.add(colour);
        if (line.includes('@')) places += to ? to.split(';').filter(Boolean).length : -1e9;
      }
  const colours = [...all].map((v) => ((p) => colorsOf('#' + p[0], p[1] ? '#' + p[1] : null))(v.split(' ')));
  colours.push(colorsOf('#FFFFFF'), colorsOf('#000000'), colorsOf('#FFFF00'), colorsOf(NIGHT), plain, sbb);
  const white = colorsOf('#FFFFFF'),
    black = colorsOf('#000000'),
    yellow = colorsOf('#FDC210'),
    buzzTrip = {},
    seven = routeColors(tram(ZURICH, '7').bg);
  const ic8Stop = '1|IC 8|Zürich HB';
  assert(
    ['T 6', 'Tram 06', 'M6'].every((ref) => lc(ZURICH, [ref]) === six) &&
      six.bg === '#D89D3E' &&
      six.line === six.bg &&
      six.dline === six.bg &&
      contrast(six.bg, six.fg) >= 4.5 &&
      tram(BERN, '9').bg !== tram(ZURICH, '9').bg &&
      tram('  städtische verkehrsbetriebe BERN ', '09').bg === tram(BERN, '9').bg &&
      lc('BLS AG (bls)', ['S1', '1']).bg !== lc(null, []).bg &&
      hue(lc('PostAuto AG', ['B99999', '99999']).bg) === 'yellow' &&
      bus(ZURICH, '32') !== bus('', '32') &&
      hue(bus(ZURICH, '70').bg) === 'white' &&
      bus(ZURICH, '8') === bus('', '8') &&
      bus(GLATTAL, '12') === bus('', '12') &&
      bus(ZURICH, '31').bg === '#' + LINE_COLOR_DATA[ZURICH.toLowerCase()]['31'] &&
      bus(BERN, '19').bg === bus(BERN, '20').bg &&
      bus(BERN, '19') !== bus('Nobody AG', '1') &&
      hue(bus('Verkehrsbetriebe Luzern AG', '1').bg) === 'red' &&
      hue(bus('Autolinee FART', '3').bg) === 'yellow' &&
      bus('STI Bus AG', '1') !== bus('Nobody AG', '1') &&
      bus('Bus und Service AG (Chur)', '3') !== bus('Nobody AG', '1') &&
      bus(BERN, 'M71').fg !== '#FFFFFF' &&
      bus(BERN, 'M71').fg !== '#14161A' &&
      s3('Wetzikon ZH') !== s3('Laufen') &&
      s3('Laufen') !== s3('Brunnen') &&
      s3('Brunnen') !== s3('Wetzikon ZH') &&
      s3('Wetzikon ZH') === s3('Bülach') &&
      s3('Laufen') === s3('Olten') &&
      s3('Nowhere | Laufen') === s3('Laufen') &&
      hue(s3().bg) === 'grey' &&
      hue(s3('Nowhere').bg) === 'grey' &&
      lc(BERN, ['T9', '9'], 'plain', 'Wabern, Tram-Endstation') === tram(BERN, '9') &&
      hue(plain.bg) === 'grey' &&
      hue(sbb.bg) === 'red' &&
      sbb.fg === '#FFFFFF' &&
      lc(BERN, ['T999', '999']) === plain &&
      lc(null, ['9']) === plain &&
      lc('', []) === plain &&
      all.size > 200 &&
      places > 0 &&
      [...all].every((v) => /^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(v)) &&
      Object.keys(LINE_COLOR_DATA).every((op) => op === op.toLowerCase().trim()) &&
      seven.color === '#000000' &&
      contrast(seven.dedge, NIGHT) > 10 &&
      colours.every(
        (c) =>
          contrast(c.bg, routeColors(c.bg).edge) >= 3 &&
          contrast(c.bg, routeColors(c.bg).dedge) >= 3 &&
          contrast(c.bg, c.fg) >= 4.5 &&
          contrast(c.line, '#FFFFFF') >= 1.25 &&
          contrast(c.dline, NIGHT) >= 2 &&
          (contrast(c.bg, '#FFFFFF') >= 1.25 || !!c.edge) &&
          (contrast(c.bg, NIGHT) >= 1.6 || !!c.dedge),
      ) &&
      white.fg === '#14161A' &&
      white.line === '#14161A' &&
      white.dline === '#FFFFFF' &&
      !!white.edge &&
      !white.dedge &&
      black.fg === '#FFFFFF' &&
      black.line === '#000000' &&
      black.dline === '#FFFFFF' &&
      !black.edge &&
      !!black.dedge &&
      yellow.line === '#FDC210' &&
      yellow.dline === '#FDC210' &&
      yellow.fg === '#14161A' &&
      !yellow.edge &&
      !yellow.dedge &&
      colorsOf('#FFF9D1', '#370033').fg === '#370033' &&
      colorsOf('#FFF9D1', '#FFFFFF').fg === '#14161A' &&
      ['IC', 'ic', 'RJ', 'RJX', 'GEX', 'BEX', 'VAE', 'S'].every((c) => categoryMode(c) === 'train') &&
      (
        [
          ['T', 'tram'],
          ['BAT', 'boat'],
          ['FUN', 'cable'],
          ['B', 'bus'],
          [null, 'bus'],
        ] as const
      ).every(([c, m]) => categoryMode(c) === m) &&
      !buzzDue(buzzTrip, ic8Stop, false, true) &&
      buzzDue(buzzTrip, ic8Stop, true, true) &&
      !buzzDue(buzzTrip, ic8Stop, true, true) &&
      buzzDue(buzzTrip, '3|S 1|Zug', true, true) &&
      !buzzDue(buzzTrip, '5|Bus 31|Bahnhof', true, false) &&
      buzzDue({}, ic8Stop, true, true),
  );
  const calls: unknown[] = [],
    nativeCalls: unknown[] = [],
    prevNav = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  const setNav = (value: unknown) => Object.defineProperty(globalThis, 'navigator', { value, configurable: true });
  try {
    setNav({ vibrate: (p: unknown) => (calls.push(p), true) });
    assert(buzzAtStop({}, 'a', true, true) && calls.length === 1 && calls[0] === BUZZ, 'vibrate');
    setNav({});
    eq(buzzAtStop({}, 'a', true, true), false);
    setNav({ vibrate: () => false });
    withGlobals(
      { Capacitor: { Plugins: { AppBridge: { vibrate: (o: unknown) => (nativeCalls.push(o), Promise.resolve()) } } } },
      () => {
        assert(buzzAtStop({}, 'b', true, true) && nativeCalls.length === 1, 'AppBridge fallback');
        withGlobals({ document: { visibilityState: 'hidden' } }, () =>
          assert(buzzAtStop({}, 'c', true, true) === false && nativeCalls.length === 1, 'no native buzz'),
        );
      },
    );
  } finally {
    if (prevNav) Object.defineProperty(globalThis, 'navigator', prevNav);
  }
});
check(true, 'live transit suite complete');
finish('live_transit');
