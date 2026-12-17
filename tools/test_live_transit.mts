// Live transit tests: ride detection, live vehicle gliding & road/tram layout, GPS filter,
// line/vehicle picker, single-flight box fetching, line colors & modes, and alight buzz.
//
//   node tools/test_live_transit.mts
import { create } from '@bufbuild/protobuf';
import { RIDE_DETECT, RIDE } from '../src/app/ride-detect.ts';
import type { RideCandidate, RideFix, RideStop, RideSeen } from '../src/app/ride-detect.ts';
import { KANTE_LIVE, oneAtATime } from '../src/live.ts';
import { DrawnLines, layRoad, railTunnels } from '../src/live-lines.ts';
import { VehicleLayout, makeOf, lengthOf, mergeAnswer, type LayoutVehicle } from '../src/live-layout.ts';
import { tileLines } from '../src/vector-lines.ts';
import { GpsFilter, GPS_FILTER } from '../src/gps-filter.ts';
import { groupLines, legNow, lineMatches, lineQuery, nearestVehicle, tripPoint } from '../src/vehicle-pick.ts';
import { categoryMode, colorsOf, contrast, lineColorOf } from '../src/line-colors.ts';
import { LINE_COLOR_DATA } from '../src/line-color-data.ts';
import { BUZZ, buzzAtStop, buzzDue } from '../src/alight-buzz.ts';
import { distKm } from '../src/geo.ts';
import { HOP_PRECISION, encodePath } from '../src/polyline.ts';
import { Basis, LiveState, Mode, PositionState, coord, pathOf, type Line, type StopCall, type Vehicle } from '../src/kante-api.ts';
import { LineSchema, OnwardSchema, StopCallSchema, VehicleSchema } from '../src/gen/kante/v1/engine_pb.js';
import { C, assert, check, eq, finish, group, motion, near, onward, test, testAsync, way } from './test-util.mts';

const distM = (a: LngLat, b: LngLat) => distKm(a, b) * 1000;
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

// ─── Ride detection (src/app/ride-detect.ts) ────────────────────────────────
group('Ride detection');
test('vehicleTimeAt, stillness, off-plan rides, planned/ambiguous rides, confirm, loops, and rank', () => {
  const { decide, confirm, motion: rideMotion, recentFixes, vehicleTimeAt, match, rank, snapshot, paceOf, vehicleKmAt } = RIDE_DETECT;
  const LAT = 46.95, LON = 7.40;
  const DX = 1 / (111.32 * Math.cos((LAT * Math.PI) / 180)), DY = 1 / 110.54;
  const east = (km: number, northKm = 0): LngLat => [LON + km * DX, LAT + northKm * DY];
  let seed = 7;
  const rnd = () => {
    seed = (seed * 16807) % 2147483647;
    return seed / 2147483647 - 0.5;
  };
  const jitter = (p: LngLat, m: number): LngLat => [p[0] + ((rnd() * 2 * m) / 1000) * DX, p[1] + ((rnd() * 2 * m) / 1000) * DY];

  const T0 = 1_800_000_000, STOP_KM = 0.5, SPEED = 8, DWELL = 20, N_STOPS = 9, hopS = (STOP_KM * 1000) / SPEED;
  const trip = (
    key: string, line: string, dep0: number,
    opts: { planned?: boolean; way?: (km: number) => LngLat; live?: boolean } = {},
  ): RideCandidate => {
    const w = opts.way || ((km: number) => east(km));
    const path: LngLat[] = [];
    for (let m = 0; m <= (N_STOPS - 1) * STOP_KM * 1000; m += 50) path.push(w(m / 1000));
    const stops: RideStop[] = [];
    for (let k = 0; k < N_STOPS; k++) {
      const arr = dep0 + k * (hopS + DWELL) - DWELL;
      stops.push({ seq: k + 1, km: k * STOP_KM, arr: k ? arr : null, dep: k < N_STOPS - 1 ? arr + DWELL : null });
    }
    return { key, line, path, stops, planned: opts.planned, live: opts.live !== false };
  };
  const kmAt = (c: RideCandidate, t: number): number => {
    for (let k = 0; k < c.stops.length; k++) {
      const dep = c.stops[k].dep, nx = c.stops[k + 1];
      if (dep == null || t <= dep) return c.stops[k].km;
      if (nx && t < nx.arr!) return c.stops[k].km + ((nx.km - c.stops[k].km) * (t - dep)) / (nx.arr! - dep);
    }
    return c.stops[c.stops.length - 1].km;
  };
  const track = (t0: number, t1: number, pos: (t: number) => LngLat, noise = 6, acc = 12, every = 2): RideFix[] => {
    const out: RideFix[] = [];
    for (let t = t0; t <= t1; t += every) out.push({ ll: jitter(pos(t), noise), t: t * 1000, acc });
    return out;
  };
  const onTrip = (c: RideCandidate, w = (km: number) => east(km)) => (t: number) => w(kmAt(c, t));

  // vehicleTimeAt
  const baseTrip = trip('a', 'B 12', T0);
  const at0 = vehicleTimeAt(baseTrip.stops, 0), mid = vehicleTimeAt(baseTrip.stops, 0.25), at1 = vehicleTimeAt(baseTrip.stops, 0.5);
  assert(!!at0 && at0[0] === T0 && at0[1] === T0, 'at first stop');
  assert(!!mid && Math.abs(mid[0] - (T0 + hopS / 2)) < 1e-6, 'halfway between stops');
  assert(!!at1 && at1[0] === T0 + hopS && at1[1] === T0 + hopS + DWELL, 'stop dwell span');
  assert(vehicleTimeAt(baseTrip.stops, 5) === null, 'past last stop');

  // not moving like a vehicle
  const bus0 = trip('b', 'B 12', T0), plan0 = trip('p', 'B 12', T0 + 480, { planned: true });
  const waiting = track(T0 - 30, T0 + 90, () => east(0, 0.01), 15, 20, 1);
  assert(decide(waiting, [bus0, plan0], (T0 + 90) * 1000).kind === 'still', 'waiting at stop');
  assert(decide(waiting.map((f, i) => (i === 60 ? { ...f, ll: east(0.4) } : f)), [bus0, plan0], (T0 + 90) * 1000).kind === 'still', 'stray fix');
  assert(decide(track(T0, T0 + 120, (t) => east((t - T0) * 0.0014), 5), [bus0, plan0], (T0 + 120) * 1000).kind === 'still', 'walking');
  assert(decide(track(T0, T0 + 90, (t) => east((t - T0) * 0.004), 5), [bus0, plan0], (T0 + 90) * 1000).kind === 'still', 'running');
  const tunnel = [...track(T0, T0 + 20, onTrip(bus0)), ...track(T0 + 140, T0 + 160, onTrip(bus0))];
  assert(recentFixes(tunnel, (T0 + 160) * 1000)[0].t === (T0 + 140) * 1000, 'tunnel gap cutoff');
  assert(decide(tunnel, [bus0, plan0], (T0 + 160) * 1000).kind === 'still', 'just out of tunnel');
  assert(rideMotion(recentFixes(track(T0 + 10, T0 + 100, onTrip(bus0)), (T0 + 160) * 1000), (T0 + 160) * 1000) === null, 'old fixes');

  // on another vehicle than planned
  const other = trip('other|2026-11-27', 'B 10', T0), planned = trip('plan|2026-11-27', 'B 12', T0 + 480, { planned: true });
  const now = T0 + 100;
  const d1 = decide(track(T0 - 20, now, onTrip(other)), [other, planned], now * 1000);
  assert(d1.kind === 'ride' && d1.cand.key === 'other|2026-11-27', 'earlier other line found');
  if (d1.kind === 'ride') {
    assert(d1.match.boardSeq === 1 && d1.match.lastSeq === 2 && d1.match.nextSeq === 3 && d1.match.score < 15, 'board/last/next/score');
  }
  const late = { ...other, stops: other.stops.map((s) => ({ ...s, arr: s.arr && s.arr + 80, dep: s.dep && s.dep + 80 })) };
  assert(decide(track(T0 + 40, now + 60, (t) => east(kmAt(other, t - 10))), [late, planned], (now + 60) * 1000).kind === 'ride', '50s early vs live');
  const earlier = trip('early|2026-11-27', 'B 12', T0);
  const de = decide(track(T0 - 20, now, onTrip(earlier)), [earlier, planned], now * 1000);
  assert(de.kind === 'ride' && de.cand.key === 'early|2026-11-27', 'earlier run of planned line');
  assert(decide(track(T0 - 20, now, onTrip(other)), [trip('x', 'B 10', T0 + 300), planned], now * 1000).kind === 'none', 'no fitting time');
  assert(decide(track(T0, T0 + 100, (t) => east(3 - (t - T0) * 0.008)), [trip('y', 'B 10', T0)], (T0 + 100) * 1000).kind === 'none', 'reverse direction');
  assert(decide(track(T0 - 20, now, (t) => east(kmAt(other, t), 0.3)), [other, planned], now * 1000).kind === 'none', '300m parallel');

  // on planned vehicle or unsure
  const p0 = trip('plan', 'B 12', T0, { planned: true }), fxPlan = track(T0 - 20, now, onTrip(p0));
  assert(decide(fxPlan, [p0], now * 1000).kind === 'planned', 'on planned');
  assert(decide(fxPlan, [p0, trip('c', 'B 10', T0 + 20)], now * 1000).kind === 'planned', 'rival 20s behind');
  const da = decide(fxPlan, [trip('d', 'B 10', T0 - 15), p0], now * 1000);
  assert(da.kind === 'planned' || da.kind === 'unsure', 'rival 15s ahead no switch');
  const plan80 = trip('p80', 'B 12', T0 + 60, { planned: true }), run = trip('run', 'B 12', T0);
  const ride80 = track(T0 - 20, now, onTrip(run)), loose = decide(ride80, [plan80], now * 1000);
  assert(loose.kind === 'planned' && loose.score >= RIDE.rivalS, 'planned loose score');
  const d80 = decide(ride80, [plan80, run], now * 1000);
  assert(d80.kind === 'ride' && d80.cand.key === 'run', '60s earlier run beats planned');
  const r1 = trip('r1', 'B 10', T0), r2 = trip('r2', 'B 10', T0 + 20);
  const bunched = decide(track(T0 - 20, now, (t) => east(kmAt(r1, t + 10))), [r1, r2, trip('p2', 'B 12', T0 + 600, { planned: true })], now * 1000);
  assert(bunched.kind === 'unsure', 'bunched');

  // shared road then diverging
  const turn = (km: number): LngLat => (km <= 1.5 ? east(km) : east(1.5, km - 1.5));
  const ten = trip('ten', 'B 10', T0), tw1 = trip('tw1', 'B 21', T0 + 25, { way: turn });
  const pDiv = trip('plan', 'B 12', T0 + 600, { planned: true }), posTurn = onTrip(tw1, turn);
  assert(decide(track(T0 + 5, T0 + 165, posTurn), [ten, tw1, pDiv], (T0 + 165) * 1000).kind === 'unsure', 'shared road unsure');
  const dAfter = decide(track(T0 + 5, T0 + 325, posTurn), [ten, tw1, pDiv], (T0 + 325) * 1000);
  assert(dAfter.kind === 'ride' && dAfter.cand.key === 'tw1', 'past divergence');

  // confirm twice in a row
  const oC = trip('o', 'B 10', T0), pC = trip('p', 'B 12', T0 + 480, { planned: true });
  const fxC = track(T0 - 20, T0 + 160, onTrip(oC));
  const atC = (t: number) => decide(fxC.filter((f) => f.t <= t * 1000), [oC, pC], t * 1000);
  let seen: RideSeen | null = null, sure = false;
  ({ seen, sure } = confirm(seen, atC(T0 + 100), (T0 + 100) * 1000));
  assert(!sure, 'first answer');
  ({ seen, sure } = confirm(seen, atC(T0 + 100), (T0 + 100) * 1000));
  assert(!sure, 'same fix again');
  ({ seen, sure } = confirm(seen, atC(T0 + 108), (T0 + 108) * 1000));
  assert(!sure, '8s later');
  ({ seen, sure } = confirm(seen, atC(T0 + 120), (T0 + 120) * 1000));
  assert(sure, '20s later believed');
  const reset = confirm(seen, { kind: 'unsure' }, (T0 + 130) * 1000);
  assert(!reset.sure && reset.seen === null, 'unsure resets');
  assert(!confirm({ key: 'o', at: (T0 - 200) * 1000, n: 1 }, atC(T0 + 100), (T0 + 100) * 1000).sure, 'stale answer');

  // walk then board, stay past stop, sprint, loops, wait then board
  const wBus = trip('w', 'B 10', T0 + 60), pW = trip('p', 'B 12', T0 + 600, { planned: true });
  const walkBoard = track(T0 + 41, T0 + 160, (t) => (t < T0 + 60 ? east(0, 0.084 - (t - T0) * 0.0014) : east(kmAt(wBus, t))));
  const dWalk = decide(walkBoard, [wBus, pW], (T0 + 160) * 1000);
  assert(dWalk.kind === 'ride' && dWalk.cand.key === 'w', 'walk then bus');

  const whole = trip('same|2026-11-27', 'B 12', T0);
  const slice = { ...whole, planned: true, stops: whole.stops.slice(0, 3), path: whole.path.filter((_, i) => i <= 20) };
  assert(decide(track(T0 - 20, T0 + 100, onTrip(whole)), [slice, whole], (T0 + 100) * 1000).kind === 'planned', 'before planned exit');
  const past = T0 + 3 * (hopS + DWELL) + 40;
  const dPast = decide(track(past - 100, past, onTrip(whole)), [slice, whole], past * 1000);
  assert(dPast.kind === 'ride' && dPast.cand.key === 'same|2026-11-27', 'stayed past stop');
  const sprint = track(T0, T0 + 90, (t) => east((t - T0) * 0.004 + Math.max(0, Math.min(10, t - T0 - 40)) * 0.003), 5);
  assert(decide(sprint, [trip('s', 'B 10', T0)], (T0 + 90) * 1000).kind === 'still', 'running with sprint');

  const loop = (km: number): LngLat => (km <= 1 ? east(km) : east(2 - km, 0.02));
  const cLoop = trip('loop', 'B 31', T0, { way: loop }), tLoop = T0 + 4 * (hopS + DWELL) - DWELL + 5;
  const mLoop = match(recentFixes(track(tLoop, tLoop + 90, onTrip(cLoop, loop), 4, 10), (tLoop + 90) * 1000), cLoop, (tLoop + 90) * 1000);
  assert(!!mLoop && mLoop.km > 2, 'loop return leg');
  const sameSt = (km: number): LngLat => (km <= 2 ? east(km) : east(4 - km));
  const sc = trip('same', 'B 32', T0, { way: sameSt }), tSame = T0 + 5 * (hopS + DWELL);
  const mSame = match(recentFixes(track(tSame, tSame + 100, onTrip(sc, sameSt), 4, 10), (tSame + 100) * 1000), sc, (tSame + 100) * 1000);
  assert(!!mSame && mSame.km > 2.5 && mSame.score < 15, 'out-and-back return leg');

  const waitBus = trip('wait', 'B 10', T0 + 70);
  const dWait = decide(track(T0, T0 + 145, (t) => (t < T0 + 70 ? east(0, 0.005) : east(kmAt(waitBus, t))), 12, 15), [waitBus, pW], (T0 + 145) * 1000);
  assert(dWait.kind === 'ride' && dWait.cand.key === 'wait' && dWait.match.boardSeq === 1, 'wait 70s then board');
  const longDwell = vehicleTimeAt(
    [{ seq: 1, km: 0, arr: null, dep: T0 }, { seq: 2, km: 2, arr: T0 + 120, dep: T0 + 420 }, { seq: 3, km: 4, arr: T0 + 540, dep: null }],
    1.985,
  );
  assert(!!longDwell && longDwell[0] === T0 + 120 && longDwell[1] === T0 + 420, 'long stop span just before stop');

  // rank / snapshot / paceOf / vehicleKmAt
  const rTen = rank(track(T0 - 20, now, onTrip(ten)), [trip('later', 'B 21', T0 + 180), ten], now * 1000);
  assert(rTen.moving && rTen.sure && rTen.ranked[0].cand.key === 'ten' && rTen.ranked[0].track, 'rank sure');
  assert(rTen.ranked[0].match.lastSeq === 2 && rTen.ranked[0].match.nextSeq === 3, 'rank stop seqs');
  const rBunch = rank(track(T0 - 20, now, (t) => east(kmAt(r1, t + 10))), [r1, r2], now * 1000);
  assert(!rBunch.sure && rBunch.ranked.length === 2, 'rank bunched');
  const tram = trip('tram', 'T 9', T0), at3 = T0 + 2 * (hopS + DWELL) - 10;
  const one: RideFix[] = [{ ll: jitter(east(1.0), 5), t: at3 * 1000, acc: 15 }];
  const rs = rank(one, [tram, trip('far', 'T 9', T0 + 900)], at3 * 1000);
  assert(!rs.moving && !rs.sure && rs.ranked.length === 1 && rs.ranked[0].cand.key === 'tram' && !rs.ranked[0].track, 'one fix standing');
  assert(rs.ranked[0].match.lastSeq === 3 && rs.ranked[0].match.nextSeq === 4 && rs.ranked[0].distM! < 30, 'stop 3->4 and distM');
  const back = trip('back', 'T 9', at3 - 6 * (hopS + DWELL) + 10, { way: (km) => east(4 - km) });
  assert(rank(one, [tram, back], at3 * 1000).ranked.length === 2 && !rank(one, [tram, back], at3 * 1000).sure, 'both directions standing');
  const east2: RideFix[] = [{ ll: east(0.94), t: (at3 - 10) * 1000, acc: 10 }, { ll: east(1.0), t: at3 * 1000, acc: 10 }];
  const rh = rank(east2, [back, tram], at3 * 1000);
  assert(rh.ranked[0]?.cand.key === 'tram' && rh.ranked[0].turn! < 10 && rh.ranked[1]?.cand.key === 'back' && rh.ranked[1].turn! > 170, 'heading east');
  const west2: RideFix[] = [{ ll: east(1.06), t: (at3 - 10) * 1000, acc: 10 }, { ll: east(1.0), t: at3 * 1000, acc: 10 }];
  assert(rank(west2, [tram, back], at3 * 1000, east(5)).ranked[0]?.cand.key === 'back', 'GPS overrides dest');
  const toEast = rank(one, [back, tram], at3 * 1000, east(5));
  assert(toEast.ranked[0]?.cand.key === 'tram' && toEast.ranked[0].toward === true && toEast.ranked[1]?.toward === false, 'dest east');
  assert(rank(one, [tram, back], at3 * 1000, east(-3)).ranked[0]?.cand.key === 'back', 'dest west');
  const courseFix: RideFix[] = [{ ll: jitter(east(1.0), 5), t: at3 * 1000, acc: 15, course: 270, speed: 8 }];
  assert(rank(courseFix, [tram, back], at3 * 1000, east(5)).ranked[0]?.cand.key === 'back', 'phone course');
  assert(rank(one, [back, tram], at3 * 1000, east(1.2)).ranked[0]?.toward === true, 'dest 200m ahead');
  const offWay: RideFix[] = [{ ll: east(1.0, 0.35), t: at3 * 1000, acc: 150 }];
  assert(snapshot(offWay, tram, at3 * 1000) === null && rank(offWay, [tram], at3 * 1000).ranked[0]?.cand.key === 'tram', 'coarse 350m off');
  const northCand = trip('north', 'B 30', T0, { way: (km) => east(km, 0.35) });
  const rNear = rank([{ ll: east(1.0, 0.35), t: at3 * 1000, acc: 15 }], [tram, northCand], at3 * 1000);
  assert(rNear.ranked.map((x) => x.cand.key).join(',') === 'north,tram', 'nearer first');
  assert(snapshot([{ ll: east(1.0, 0.3), t: at3 * 1000, acc: 15 }], tram, at3 * 1000) === null, 'snapshot off-way');
  assert(snapshot(one, tram, (at3 + 60) * 1000) === null, 'snapshot stale');
  assert(rank([{ ll: east(1.3), t: (at3 - 10) * 1000, acc: 500 }, ...one], [tram], at3 * 1000).ranked[0]?.cand.key === 'tram', 'coarse prior fix');
  const lateTen = { ...ten, live: false, stops: ten.stops.map((s) => ({ ...s, arr: s.arr && s.arr + 80, dep: s.dep && s.dep + 80 })) };
  const hereKm = kmAt(ten, now);
  const starters = [20, 21, 22].map((dt, k) => trip(`start${k}`, `B ${30 + k}`, now + dt, { way: (km) => east(hereKm + km) }));
  const rm = rank(track(T0 + 10, now, onTrip(ten)), [...starters, lateTen], now * 1000);
  assert(rm.ranked[0]?.cand.key === 'ten' && rm.ranked[0].track && !rm.sure, 'moving beats starters');
  assert(paceOf(track(T0, T0 + 60, (t) => east(0.2 + 0.0013 * (t - T0)), 3, 8, 5), (T0 + 60) * 1000) === 'walk', 'pace walk');
  assert(paceOf(track(T0, T0 + 60, () => east(0.2), 3, 8, 5), (T0 + 60) * 1000) === 'still', 'pace still');
  assert(rank(track(T0 - 20, now, onTrip(ten)), [ten], now * 1000).pace === 'vehicle', 'pace vehicle');
  assert(
    vehicleKmAt(ten.stops, T0 - 60) === 0 && Math.abs(vehicleKmAt(ten.stops, T0 + hopS / 2)! - 0.25) < 1e-9
      && vehicleKmAt(ten.stops, T0 + hopS + 5) === 0.5 && vehicleKmAt(ten.stops, T0 + 8 * (hopS + DWELL) + 600) === null,
    'vehicleKmAt',
  );
  assert(rank(track(T0 - 20, now, onTrip(ten)), [trip('x', 'B 10', T0 + 600)], now * 1000).ranked.length === 0, 'no vehicle');
});

// ─── Live gliding, layout, roads, tunnels, and vector tiles ─────────────────
group('Live vehicles: glide, layout, roads & vector tiles');
test('glide, hopPointAt, wayShare, line refiner, and bodyAt', () => {
  const { glide, hopFrac, hopPointAt, decodePolyline, showVehicle, wayShare, setLineRefiner, bodyAt } = KANTE_LIVE;

  for (const [start, initTarget, steps, tol] of [[0.3, 0.5, 500, 0.002], [0.5, 0.4, 375, 0.003]] as const) {
    let f: number = start, target: number = initTarget, maxStep = 0, back = false;
    for (let i = 0; i < steps; i++) {
      const next = glide(f, target, 0.01, 0.08);
      maxStep = Math.max(maxStep, (next - f) / 0.08);
      back ||= next < f - 1e-12;
      f = next;
      target += 0.01 * 0.08;
    }
    assert(!back && maxStep <= 0.02 + 1e-9 && Math.abs(f - target) < tol, `glide ${start}->${initTarget}`);
  }
  eq(glide(0.1, 0.9, 0.01, 0.08), 0.9);
  eq(glide(null, 0.4, 0.01, 0.08), 0.4);
  eq(glide(0.8, 0.1, 0.01, 0.016), 0.8);
  let km = 1.0;
  for (let t = 0; t < 15; t += 0.05) km = glide(km, 1.2, 0, 0.05, 0.5);
  near(km, 1.2, 0.002);

  const A: LngLat = [7.44, 46.94], B: LngLat = [7.45465, 46.94], CC: LngLat = [7.45465, 46.95];
  let s = showVehicle(null, { from: C(A), to: C(B), dep: 0, arr: 100, nextSeq: 2, frac: 0.92, t: 92 }, 92, 0), worst = 0;
  const bc = { from: C(B), to: C(CC), dep: 100, arr: 200, nextSeq: 3, frac: 0.07, t: 107 };
  for (let ms = 80; ms <= 20000; ms += 80) {
    const next = showVehicle(s, bc, 107 + ms / 1000, ms);
    worst = Math.max(worst, distM(s.ll, next.ll));
    s = next;
  }
  assert(worst < 2, `cross-stop frame jump ${worst}`);
  const atA = { from: C(A), to: C(A), dep: 130, arr: 0, nextSeq: 1, point: C(A), onward: onward({ nextSeq: 2, to: C(B), dep: 100, arr: 200 }) };
  let w = showVehicle(null, atA, 110, 0), back = 0;
  const shownOut = w.ll, late = { ...atA, dep: 140, onward: onward({ ...atA.onward, dep: 140, arr: 240 }) };
  for (let ms = 80; ms <= 5000; ms += 80) {
    w = showVehicle(w, late, 110 + ms / 1000, ms);
    back = Math.max(back, distM(shownOut, A) - distM(w.ll, A));
  }
  assert(distKm(shownOut, A) > 0.05 && back < 0.5, 'delay while leaving waits');
  const hop = { from: C(A), to: C(B), dep: 0, arr: 100, nextSeq: 2, frac: 0.3, t: 30 };
  const s1 = showVehicle(null, hop, 30, 0), s2 = showVehicle(s1, { ...hop, arr: 160, frac: 0.25, t: 40 }, 30.08, 80);
  assert(distM(s1.ll, s2.ll) < 3, 'new times same hop no jump');

  const enc = '_~n}G_cll@?qzAo}@?', pts = decodePolyline(enc);
  assert(pts.length === 3 && Math.abs(pts[1][0] - pts[0][0] - 0.01465) < 1e-6, 'polyline decode');
  const v = { from: C(pts[0]), to: C(pts[2]), dep: 1000, arr: 1100, way: way(enc), frac: 0.25, t: 1000 };
  const mid = hopPointAt(v, 0.5);
  assert(Math.abs(mid[0] - pts[1][0]) < 2e-4 && Math.abs(mid[1] - pts[1][1]) < 2e-4, 'corner midpoint');
  near(hopFrac(v, 1025), 0.5, 1e-9);
  const q = hopPointAt({ ...v, way: way('_~n}Gq~nl@o}@?', { span: [0.5, 1] }) }, 0.75);
  near(q[1], (pts[1][1] + pts[2][1]) / 2, 2e-4);

  const mot = motion(1.2, 1.2, 9.62, 500);
  near(wayShare(mot, 60, 5 / 60) * 500, 15, 0.1);
  near(wayShare(mot, 60, 0.5), 0.5, 0.01);
  assert(Math.abs(wayShare(mot, 60, 1) - 1) < 1e-6 && wayShare(mot, 60, 0) === 0 && wayShare(null, 60, 0.3) === 0.3, 'wayShare ends');

  const rawCum = (ps: LngLat[]) => ps.map((_, k) => ps.slice(1, k + 1).reduce((acc, p, j) => acc + distKm(ps[j], p), 0));
  const base = { from: C([0, 0]), to: C([1, 1]), dep: 0, arr: 100, way: way(enc) };
  try {
    setLineRefiner((ps) => ({ pts: ps.map(([x, y]) => [x, y + 0.00001] as LngLat), cum: rawCum(ps), complete: true }));
    const tramP = hopPointAt({ ...base, line: { mode: Mode.TRAM } }, 0.25), busP = hopPointAt({ ...base, line: { mode: Mode.BUS } }, 0.25);
    near(busP[1] - tramP[1], 0.00001, 1e-9);
    setLineRefiner((ps) => ({ pts: ps.map(([x, y], k) => [x, y + 0.0001 * k] as LngLat), cum: rawCum(ps), complete: true }));
    near(hopPointAt({ ...base, line: { mode: Mode.BUS } }, 0.25)[0], tramP[0], 1e-9);
  } finally {
    setLineRefiner(null);
  }

  const polyLen = (ps: LngLat[]) => ps.slice(1).reduce((acc, p, k) => acc + distM(ps[k], p), 0);
  const tramV = { from: C(A), to: C(CC), dep: 0, arr: 100, way: way(enc), line: { mode: Mode.TRAM } };
  const bMid = bodyAt(tramV, 0.5, 40)!, b0 = bodyAt(tramV, 0, 40)!;
  assert(Math.abs(polyLen(bMid) - 40) < 0.5 && bMid.length === 3 && Math.abs(polyLen(b0) - 40) < 0.5 && b0[0][0] < 7.44, 'bodyAt corner & start');
  const st = {
    from: C(A), to: C(A), dep: 0, arr: 0, point: C(A), line: { mode: Mode.TRAM },
    onward: onward({ nextSeq: 2, to: C(CC), dep: 10, arr: 100, way: way(enc) }),
  };
  assert(Math.abs(polyLen(bodyAt(st, 0, 40)!) - 40) < 0.5 && bodyAt({ ...st, onward: undefined }, 0, 40) === null, 'bodyAt standing');
});

test('VehicleLayout tram makes, stop bars, queueing, road snapping, tunnels & MVT tiles', () => {
  const { showVehicle } = KANTE_LIVE;
  const O: LngLat = [7.44, 46.95], KX = 111320 * Math.cos((O[1] * Math.PI) / 180), KY = 110540;
  const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
  const enc = (pts: LngLat[]) => encodePath(pts, HOP_PRECISION);

  for (const [operator, name, count, length] of [
    ['Basler Verkehrsbetriebe', '3', 7, 42.86], ['Basler Verkehrsbetriebe', '15', 5, 31.63],
    ['Städtische Verkehrsbetriebe Bern', '6', 7, 42.5], ['Städtische Verkehrsbetriebe Bern', '9', 7, 41.45],
    ['Verkehrsbetriebe Zürich', '10', 5, 36], ['Verkehrsbetriebe Zürich', '11', 7, 42.86],
    ['Transports Publics Genevois', '14', 6, 44], ['Baselland Transport', '10', 6, 44.89],
    ['Baselland Transport', '19', 7, 44.18], ['Other', '15', 5, 41],
  ] as const) {
    const make = makeOf({ mode: Mode.TRAM, operator, name });
    assert(make.parts.length === count && Math.abs(lengthOf(make) - length) < 0.001, `${operator} ${name}`);
  }

  try {
    for (const dir of [-1, 1]) {
      const A = at(-80 * dir, 0), B = at(0, 0), D = at(0, 80 * dir);
      const inbound = { from: C(A), to: C(B), dep: 0, arr: 60, way: way(enc([A, B])), line: { mode: Mode.TRAM } };
      const outward = { from: C(B), to: C(D), dep: 75, arr: 135, way: way(enc([B, D])), nextSeq: 3 };
      const onOut = onward({ nextSeq: outward.nextSeq, to: outward.to, dep: outward.dep, arr: outward.arr, way: outward.way });
      const dwell = { ...inbound, from: C(B), to: C(B), way: undefined, onward: onOut };
      const bodies = [
        KANTE_LIVE.bodyAt({ ...inbound, onward: onOut }, 1, 42),
        KANTE_LIVE.bodyAt(dwell, 0, 42, inbound),
        KANTE_LIVE.bodyAt({ ...outward, line: inbound.line }, 0, 42, inbound),
      ];
      assert(bodies.every((b) => b && distM(b[0], bodies[0]![0]) < 0.1 && distM(b.at(-1)!, bodies[0]!.at(-1)!) < 0.1), `bend dir ${dir}`);
      const end = KANTE_LIVE.bodyAt({ ...dwell, onward: undefined }, 0, 42, inbound)!;
      assert(Math.abs(distM(end[0], B) - 21) < 1 && Math.abs(distM(end.at(-1)!, B) - 21) < 1, `terminus dir ${dir}`);
      KANTE_LIVE.setTramMarks((p) => (distM(p, B) < 1 ? B : null));
      const halt = KANTE_LIVE.bodyAt(dwell, 0, 42, inbound)!;
      const marked = [
        KANTE_LIVE.bodyAt({ ...inbound, onward: onOut }, 1, 42)!, halt,
        KANTE_LIVE.bodyAt({ ...outward, line: inbound.line }, 0, 42, inbound)!,
        KANTE_LIVE.bodyAt({ ...dwell, onward: undefined }, 0, 42, inbound)!,
      ];
      assert(marked.every((b) => distM(b.at(-1)!, B) < 1 && distM(b[0], halt[0]) < 1), `stop bar dir ${dir}`);
      KANTE_LIVE.setTramMarks(() => at(0, 12));
      eq(KANTE_LIVE.stopInset(dwell, 0, 42), 0);
      KANTE_LIVE.setTramMarks(null);
    }

    for (const missed of ['inbound', 'outbound']) {
      const A = at(-200, 0), B = at(0, 0), D = at(200, 0), off = at(3.79, 0);
      const rec = {
        tripId: 'bar', t: 0, serviceDate: 'd', line: { mode: Mode.TRAM, operator: 'BVB', name: '3' },
        from: C(A), to: C(B), dep: 0, arr: 60, nextSeq: 1, way: way(enc([A, missed === 'inbound' ? off : B])),
        onward: onward({ to: C(D), nextSeq: 2, dep: 70, arr: 130, way: way(enc([missed === 'outbound' ? off : B, D])) }),
      };
      KANTE_LIVE.setTramMarks((p) => (p === B ? B : null));
      const layout = new VehicleLayout<LayoutVehicle>();
      let prev = -Infinity, forward = true, maxStep = 0;
      for (let ms = 58000; ms <= 75000; ms += 50) {
        layout.step([rec], ms / 1000, ms);
        const cars = layout.place([rec], ms, () => true)[0].cars!;
        const mid = (cars[0][0][0] + cars.at(-1)![1][0]) / 2;
        if (Number.isFinite(prev)) maxStep = Math.max(maxStep, (mid - prev) * KX);
        forward &&= mid >= prev - 0.05 / KX;
        prev = mid;
      }
      assert(forward && maxStep < 1, `${missed} endpoint off bar`);
      KANTE_LIVE.setTramMarks(null);
    }

    const A = at(0, 0), B = at(500, 0), D = at(1000, 0);
    const ab = {
      from: C(A), to: C(B), dep: 0, arr: 60, nextSeq: 2, frac: 0.9, t: 54,
      way: way(enc([A, B])), onward: onward({ nextSeq: 3, to: C(D), dep: 90, arr: 150, way: way(enc([B, D])) }),
    };
    let s = showVehicle(null, ab, 61, 0), back = 0, last = s.ll;
    assert(distM(s.ll, B) < 1.5, 'stands at stop past arrival');
    for (let ms = 16; ms < 3000; ms += 16) {
      s = showVehicle(s, { ...ab, frac: 0.99, t: 59.4 }, 61 + ms / 1000 - 0.8, ms);
      if (distM(B, last) < distM(B, s.ll)) back = Math.max(back, distM(last, s.ll));
      last = s.ll;
    }
    assert(back < 0.01, 'stale pre-arrival answer');
    let w = showVehicle(null, { from: C(B), to: C(D), dep: 90, arr: 150, nextSeq: 3, frac: 0.2, t: 102, way: way(enc([B, D])) }, 102, 0);
    const shownAt = w.ll;
    let wBack = 0, wLast = w.ll;
    for (let ms = 16; ms < 12000; ms += 16) {
      w = showVehicle(w, { ...ab, frac: 0.5, t: 103, dep: 70, arr: 130 }, 103 + ms / 1000, ms);
      if (distM(w.ll, D) > distM(wLast, D) + 1e-6) wBack = Math.max(wBack, distM(w.ll, wLast));
      wLast = w.ll;
    }
    assert(wBack === 0 && (w.v || 0) === 0 && distM(w.ll, shownAt) <= (500 / 60) ** 2 / 4 + 1, 'braking on delay');

    const S = at(0, 0), N = at(400, 0), P = at(-400, 0), line = { mode: Mode.TRAM, name: '9', category: 'T' };
    KANTE_LIVE.setTramMarks((p) => (distM(p, S) < 1 ? S : null));
    const first: LayoutVehicle = {
      tripId: 'a', serviceDate: 'd', line, t: 0, from: C(S), to: C(S), dep: 200, arr: 0, nextSeq: 5, point: C(S),
      onward: onward({ nextSeq: 6, to: C(N), dep: 200, arr: 260, way: way(enc([S, N])) }),
    };
    const second = (tt: number): LayoutVehicle => ({
      tripId: 'b', serviceDate: 'd', line, t: tt, from: C(P), to: C(S), dep: 0, arr: 60, nextSeq: 5, frac: tt / 60,
      way: way(enc([P, S])), onward: onward({ nextSeq: 6, to: C(N), dep: 300, arr: 360, way: way(enc([S, N])) }),
    });
    const L = new VehicleLayout<LayoutVehicle>();
    let lastFront: LngLat | null = null, qBack = 0, gap = Infinity;
    for (let ms = 0; ms < 70000; ms += 50) {
      const tt = ms / 1000, list = [first, second(Math.min(60, tt))];
      L.step(list, tt, ms);
      const placed = L.place(list, ms, () => true);
      const b = placed.find((x) => x.k === 'b|d')!, a = placed.find((x) => x.k === 'a|d')!;
      const front = b.cars!.at(-1)![1], tail = a.cars![0][0];
      if (lastFront && front[0] < lastFront[0]) qBack = Math.max(qBack, distM(front, lastFront));
      lastFront = front;
      if (tt > 50) gap = Math.min(gap, (tail[0] - front[0]) * KX);
    }
    assert(qBack < 0.01 && gap > 0, 'queue behind standing tram');
    const L3 = new VehicleLayout<LayoutVehicle>();
    const list3 = (['x', 'y', 'z'] as const).map((k, i): LayoutVehicle => ({
      tripId: k, serviceDate: 'd', line, t: 0, from: C(S), to: C(S), dep: (i + 1) * 30, arr: 0, nextSeq: 5, point: C(S),
      onward: onward({ nextSeq: 6, to: C(N), dep: (i + 1) * 30, arr: (i + 1) * 30 + 60, way: way(enc([S, N])) }),
      behind: way(enc([P, S])),
    }));
    L3.step(list3, 0, 0);
    const pl3 = L3.place(list3, 0, () => true);
    const xs = ['x', 'y', 'z']
      .map((k) => {
        const c = pl3.find((x) => x.k === k + '|d')!.cars!;
        return (c[0][0][0] + c.at(-1)![1][0]) / 2;
      })
      .sort((a, b) => b - a);
    assert((xs[0] - xs[1]) * KX > 39.5 && (xs[1] - xs[2]) * KX > 39.5, 'three queued at stop');
    let merged = mergeAnswer<LayoutVehicle & { missed?: number }>([], [second(10), { ...second(10), tripId: 'c' }]);
    merged = mergeAnswer(merged, [second(10)]);
    assert(merged.length === 2 && merged[1].missed === 1, 'kept on first miss');
    eq(mergeAnswer(mergeAnswer(merged, [second(10)]), [second(10)]).length, 1);
  } finally {
    KANTE_LIVE.setTramMarks(null);
  }

  // bus road snapping & tunnels/bridges
  const lines = new DrawnLines();
  lines.add('t', [
    { cls: 'secondary', tunnel: false, bridge: false, oneway: false, pts: [at(-50, 2), at(200, 2), at(200, 200)] },
    { cls: 'minor', tunnel: false, bridge: false, oneway: false, pts: [at(-50, -9), at(300, -9)] },
  ]);
  const raw = [at(0, 0), at(198, 0), at(198, 150)], laid = layRoad(raw, lines);
  assert(
    laid.pts.slice(3, 30).every((p) => {
      const o = (p[1] - O[1]) * KY;
      return o > 0.9 && o < 1.1;
    }),
    'bus 1m right of road',
  );
  assert(Math.abs(laid.cum.at(-1)! * 1000 - 348) < 1 && laid.complete === false, 'road length & complete flag');
  let maxSide = 0;
  for (let k = 1; k < laid.pts.length; k++) {
    maxSide = Math.max(maxSide, Math.abs(distM(laid.pts[k - 1], laid.pts[k]) - (laid.cum[k] - laid.cum[k - 1]) * 1000));
  }
  assert(maxSide < 2, 'no sideways step');
  const E = at(198, 150), bus = { mode: Mode.BUS, name: '12', category: 'B' };
  const arrBus = { from: C(at(0, 0)), to: C(E), dep: 0, arr: 60, nextSeq: 9, frac: 1, t: 60, way: way(enc(raw)), line: bus };
  const b1 = KANTE_LIVE.bodyAt(arrBus, 1, 18)!;
  const b2 = KANTE_LIVE.bodyAt({ from: C(E), to: C(E), dep: 60, arr: 60, nextSeq: 9, point: C(E), line: bus }, 0, 18, arrBus)!;
  assert(distM(b1.at(-1)!, E) < 0.6 && distM(b2.at(-1)!, b1.at(-1)!) < 0.6, 'bus front at terminus');
  assert(distM(layRoad([at(0, 500), at(100, 500)], lines).pts[0], at(0, 500)) < 0.01, 'far road fallback');

  const piece = (from: number, to: number, tunnel: boolean, bridge: boolean) => ({
    cls: 'rail', tunnel, bridge, oneway: false, pts: [at(from, 1), at(to, 1)],
  });
  const rails = new DrawnLines(), roads = new DrawnLines(), short = new DrawnLines();
  rails.add('t', [piece(-50, 200, false, false), piece(200, 400, false, true), piece(400, 600, false, false), piece(600, 850, true, false)]);
  const rt = railTunnels([at(0, 0), at(800, 0)], rails);
  const lvl = (a: number, b: number) => [...rt.tunnel].filter((_, k) => rt.cum[k] * 1000 > a && rt.cum[k] * 1000 < b);
  assert(
    lvl(220, 380).every((x) => x === 2) && lvl(0, 180).every((x) => x === 0)
      && lvl(420, 580).every((x) => x === 0) && lvl(620, 780).every((x) => x === 1),
    'rail bridge/ground/tunnel',
  );
  roads.add('t', [{ cls: 'secondary', tunnel: false, bridge: true, oneway: false, pts: [at(-50, 2), at(300, 2)] }]);
  assert(layRoad([at(0, 0), at(200, 0)], roads).tunnel!.every((x) => x === 2), 'road bridge');
  short.add('t', [piece(-50, 100, false, false), piece(100, 120, false, true), piece(120, 250, false, false)]);
  const s2 = railTunnels([at(0, 0), at(200, 0)], short);
  assert([...s2.tunnel].filter((_, k) => s2.cum[k] * 1000 > 102 && s2.cum[k] * 1000 < 118).every((x) => x === 2), '20m short bridge');

  // MVT vector tile decoding & edge clip
  const bytes: number[] = [], geom: number[] = [], feat: number[] = [], tags: number[] = [], val: number[] = [], layer: number[] = [];
  const vi = (v: number, out: number[]) => {
    while (v >= 0x80) {
      out.push((v & 0x7f) | 0x80);
      v = Math.floor(v / 128);
    }
    out.push(v);
  };
  const fld = (f: number, w: number, out: number[]) => vi((f << 3) | w, out);
  const lf = (f: number, body: number[], out: number[]) => {
    fld(f, 2, out);
    vi(body.length, out);
    out.push(...body);
  };
  const zz = (n: number) => (n << 1) ^ (n >> 31);
  for (const v of [(1 << 3) | 1, zz(100), zz(100), (1 << 3) | 2, zz(100), zz(4096)]) vi(v, geom);
  vi(0, tags);
  vi(0, tags);
  lf(2, tags, feat);
  fld(3, 0, feat);
  vi(2, feat);
  lf(4, geom, feat);
  lf(1, [...Buffer.from('rail')], val);
  lf(1, [...Buffer.from('transportation')], layer);
  lf(2, feat, layer);
  lf(3, [...Buffer.from('class')], layer);
  lf(4, val, layer);
  fld(5, 0, layer);
  vi(4096, layer);
  lf(3, layer, bytes);

  const mvt = new Uint8Array(bytes);
  const ls = tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['rail']));
  const whole = tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['rail']), false);
  assert(ls.length === 1 && ls[0].cls === 'rail' && ls[0].pts.length === 2, 'MVT rail line read');
  assert(distM(ls[0].pts[0], ls[0].pts[1]) < distM(whole[0].pts[0], whole[0].pts[1]) - 30, 'MVT clipped to tile edge');
  eq(tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['primary'])).length, 0);
});

// ─── GPS filter (src/gps-filter.ts) ─────────────────────────────────────────
group('GPS filter');
test('precise pass-through, coarse smoothing, turning, train speed, outliers & gaps', () => {
  const O: LngLat = [7.4405, 46.9485], KX = 111195 * Math.cos((O[1] * Math.PI) / 180), KY = 111195;
  const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
  const off = (p: LngLat, e: number, n: number) => Math.hypot((p[0] - O[0]) * KX - e, (p[1] - O[1]) * KY - n);
  let seed = 11;
  const rnd = () => {
    seed = (seed * 16807) % 2147483647;
    return seed / 2147483647 - 0.5;
  };

  const f1 = new GpsFilter();
  let sameRaw = true;
  for (let k = 0; k < 20; k++) {
    const ll = at(k * 1.4 + rnd() * 6, rnd() * 6), r = f1.update({ ll, acc: 8, t: k * 1000 });
    sameRaw &&= r.raw && r.taken && r.ll === ll && r.acc === 8;
  }
  const jump = f1.update({ ll: at(800, 0), acc: 10, t: 20000 });
  assert(sameRaw && jump.raw && off(jump.ll, 800, 0) < 0.01, 'precise pass-through');

  const f2 = new GpsFilter();
  let worstCoarse = 0, minAcc = Infinity;
  for (let k = 0; k < 60; k++) {
    const coarse = k % 2 === 1;
    const ll = coarse ? at(100 * Math.sin(k), 100 * Math.cos(k)) : at(rnd() * 8, rnd() * 8);
    const r = f2.update({ ll, acc: coarse ? 150 : 10, t: k * 1000 });
    if (coarse) {
      worstCoarse = Math.max(worstCoarse, off(r.ll, 0, 0));
      minAcc = Math.min(minAcc, r.acc);
    }
  }
  assert(worstCoarse < 15 && minAcc < 30, 'coarse among precise');

  const f3 = new GpsFilter();
  let rawSum = 0, keptSum = 0, floorOk = true;
  for (let k = 0; k < 90; k++) {
    const ll = at(rnd() * 120, rnd() * 120), r = f3.update({ ll, acc: 70, t: k * 1000, speed: 0 });
    if (k > 10) {
      rawSum += off(ll, 0, 0);
      keptSum += off(r.ll, 0, 0);
    }
    floorOk &&= r.acc >= GPS_FILTER.MIN_M && r.acc <= 70 + 1e-9;
  }
  assert(keptSum < rawSum / 2 && floorOk, 'coarse standing & accuracy floor');

  const f4 = new GpsFilter();
  let wWalk = 0;
  for (let k = 0; k <= 100; k++) {
    const [e, n] = k <= 60 ? [1.4 * k, 0] : [84, 1.4 * (k - 60)];
    const r = f4.update({ ll: at(e + rnd() * 50, n + rnd() * 50), acc: 40, t: k * 1000, speed: 1.4 });
    if (k > 5) wWalk = Math.max(wWalk, off(r.ll, e, n));
  }
  assert(wWalk < 40, 'walking with turn');

  const f5 = new GpsFilter(), f6 = new GpsFilter();
  let wTrain = 0, sNoSpd = 0, rNoSpd = 0;
  for (let k = 0; k <= 120; k++) {
    const r = f5.update({ ll: at(30 * k + rnd() * 80, rnd() * 80), acc: 60, t: k * 1000, speed: 30 });
    if (k > 10) wTrain = Math.max(wTrain, off(r.ll, 30 * k, 0));
    const ll = at(15 * k + rnd() * 120, rnd() * 120), r2 = f6.update({ ll, acc: 100, t: k * 1000 });
    if (k > 15) {
      sNoSpd += off(r2.ll, 15 * k, 0);
      rNoSpd += off(ll, 15 * k, 0);
    }
  }
  assert(wTrain < 55 && sNoSpd < 1.5 * rNoSpd, 'train with & without speed');

  const f7 = new GpsFilter();
  for (let k = 0; k < 10; k++) f7.update({ ll: at(rnd() * 6, rnd() * 6), acc: 8, t: k * 1000 });
  const stray = f7.update({ ll: at(900, 0), acc: 100, t: 10000 });
  const back = f7.update({ ll: at(5, 0), acc: 100, t: 11000 });
  f7.update({ ll: at(900, 0), acc: 100, t: 12000 });
  const two = f7.update({ ll: at(905, 10), acc: 100, t: 14500 });
  assert(!stray.taken && off(stray.ll, 0, 0) < 10 && back.taken && two.taken && off(two.ll, 905, 10) < 1, 'outlier rejection & tunnel exit');

  const g = new GpsFilter();
  g.update({ ll: at(0, 0), acc: 8, t: 0 });
  g.update({ ll: at(3000, 0), acc: 900, t: 1000 });
  assert(!g.update({ ll: at(3010, 0), acc: 900, t: 3500 }).taken && g.update({ ll: at(3020, 0), acc: 900, t: 5000 }).taken, '900m network needs 3 fixes');

  const h = new GpsFilter();
  h.update({ ll: at(0, 0), acc: 8, t: 0 });
  const later = h.update({ ll: at(4000, 0), acc: 100, t: 40000 });
  assert(later.taken && later.raw, '40s gap resets');

  const kF = new GpsFilter();
  for (let s = 0; s <= 20; s++) kF.update({ ll: at(30 * s, 0), acc: 10, t: s * 1000, speed: 30 });
  for (const s of [60, 64, 68, 72]) kF.update({ ll: at(1000, 60), acc: 10, t: s * 1000 });
  assert(off(kF.update({ ll: at(1000, -60), acc: 40, t: 85000 }).ll, 1000, 0) < 25, 'velocity decays after gap');
});

// ─── Vehicle picker (src/vehicle-pick.ts) ───────────────────────────────────
group('Vehicle picker');
test('lineQuery, lineMatches, groupLines, nearestVehicle, tripPoint & legNow', () => {
  for (const [text, want] of [
    ['9', { mode: null, cat: '', num: '9' }], ['Tram 9', { mode: 'tram', cat: '', num: '9' }],
    ['tram9', { mode: 'tram', cat: '', num: '9' }], ['Bus 12', { mode: 'bus', cat: '', num: '12' }],
    ['bus12', { mode: 'bus', cat: '', num: '12' }], ['S1', { mode: null, cat: 's', num: '1' }],
    ['s 1', { mode: null, cat: 's', num: '1' }], ['IC 8', { mode: null, cat: 'ic', num: '8' }],
    ['IC8', { mode: null, cat: 'ic', num: '8' }], ['T9', { mode: 'tram', cat: '', num: '9' }],
    ['Linie 10', { mode: null, cat: '', num: '10' }], ['linie10', { mode: null, cat: '', num: '10' }],
    ['N1', { mode: null, cat: 'n', num: '1' }], ['Bus N1', { mode: 'bus', cat: 'n', num: '1' }],
    ['S-Bahn 3', { mode: 'rail', cat: '', num: '3' }], ['Tram 09', { mode: 'tram', cat: '', num: '9' }],
    ['Kramgasse 9', null], ['3011', null], ['Bern', null], ['Bahnhofstrasse 12', null], ['', null],
  ] as [string, unknown][]) assert(same(lineQuery(text), want), `lineQuery("${text}")`);

  const L = (name: string, category: string, mode: Mode, operator = 'X'): Line => create(LineSchema, { name, category, mode, operator });
  const tram9 = L('9', 'T', Mode.TRAM), bus9 = L('9', 'B', Mode.BUS), s9 = L('S9', 'S', Mode.RAIL), ic8 = L('IC8', 'IC', Mode.RAIL);
  const s1 = L('S1', 'S', Mode.RAIL), n1 = L('N1', 'B', Mode.BUS), bus12 = L('12', 'B', Mode.BUS), ir9 = L('IR9', 'IR', Mode.RAIL);
  const q = (t: string) => lineQuery(t)!;
  assert(lineMatches(q('9'), tram9) && lineMatches(q('9'), bus9) && !lineMatches(q('9'), s9) && !lineMatches(q('9'), ir9), 'bare 9');
  assert(lineMatches(q('Tram 9'), tram9) && !lineMatches(q('Tram 9'), bus9), 'Tram 9');
  assert(lineMatches(q('Bus 12'), bus12) && !lineMatches(q('Tram 12'), bus12), 'Bus 12');
  assert(lineMatches(q('S1'), s1) && !lineMatches(q('S1'), s9), 'S1');
  assert(lineMatches(q('IC 8'), ic8) && lineMatches(q('ic8'), ic8) && !lineMatches(q('IR 8'), ic8), 'IC 8');
  assert(lineMatches(q('N1'), n1) && !lineMatches(q('1'), n1) && !lineMatches(q('1'), L('N1', 'N', Mode.BUS)) && lineMatches(q('Zug 9'), s9), 'N1 / Zug 9');

  const V = (line: Line, pos: LngLat, headsign: string, to: LngLat = pos, tripId = Math.random().toString(36)): Vehicle => {
    const v = create(VehicleSchema, {
      tripId, serviceDate: '2026-11-27', headsign, from: coord(pos), to: coord(to), dep: 0, arr: 0, nextStop: '', nextSeq: 2,
      live: LiveState.OBSERVED, frac: 0, basis: Basis.FORECAST, liveInfo: { state: LiveState.OBSERVED }, point: coord(pos),
    });
    v.line = line;
    return v;
  };
  const here: LngLat = [7.44, 46.95];
  const bern9a = V(tram9, [7.445, 46.95], 'Wabern'), bern9b = V(tram9, [7.46, 46.95], 'Wankdorf'), bern9c = V(tram9, [7.43, 46.94], 'Wabern');
  const bus9v = V(bus9, [7.441, 46.951], 'Bümpliz');
  const groups = groupLines(
    q('9'),
    [bern9a, bern9b, bern9c, V(L('9', 'T', Mode.TRAM, 'VBZ'), [8.54, 47.37], 'Triemli'), bus9v, V(s9, here, 'Biel')],
    here,
  );
  assert(
    groups.length === 3 && groups[0].line === bus9 && groups[1].line === tram9
      && same(groups[1].headsigns, ['Wabern', 'Wankdorf']) && groups[1].vehicles[0] === bern9a && groups[1].vehicles.length === 3,
    'groupLines',
  );

  const away = V(tram9, [7.442, 46.95], 'Wabern', [7.45, 46.95]), coming = V(tram9, [7.43, 46.95], 'Wankdorf', [7.435, 46.95]);
  assert(nearestVehicle([away, coming], here, true)?.v === coming && nearestVehicle([away, coming], here, true)?.coming, 'coming preferred');
  const pick2 = nearestVehicle([away, coming], here, false);
  assert(pick2?.v === away && !pick2.coming && nearestVehicle([], here, true) === null, 'nearest fallback & empty');
  const standing = create(VehicleSchema, {
    ...V(tram9, [7.436, 46.95], 'Wankdorf'), onward: create(OnwardSchema, { nextSeq: 3, to: coord([7.438, 46.95]), dep: 0, arr: 0 }),
  });
  standing.line = tram9;
  eq(nearestVehicle([away, standing], here, true)?.v, standing);

  const call = (seq: number, lon: number): StopCall => create(StopCallSchema, { seq, quay: { pos: coord([lon, 46.95]) } });
  const trip = {
    calls: [call(1, 7.40), call(2, 7.41), call(3, 7.42)],
    path: pathOf([[7.40, 46.95], [7.405, 46.96], [7.41, 46.95], [7.42, 46.95]]),
    pathAt: [0, 2, 3],
  };
  const nearLL = (a: LngLat | null, b: LngLat) => !!a && Math.abs(a[0] - b[0]) < 1e-6 && Math.abs(a[1] - b[1]) < 1e-6;
  assert(nearLL(tripPoint(trip, { state: PositionState.AT, seq: 2, frac: 0 }), [7.41, 46.95]), 'tripPoint AT');
  assert(nearLL(tripPoint(trip, { state: PositionState.BETWEEN, seq: 1, nextSeq: 2, frac: 0.5 }), [7.405, 46.96]), 'tripPoint BETWEEN');
  assert(nearLL(tripPoint({ calls: trip.calls }, { state: PositionState.BETWEEN, seq: 2, nextSeq: 3, frac: 0.25 }), [7.4125, 46.95]), 'tripPoint straight');
  assert(tripPoint(trip, { state: PositionState.BEFORE_START, seq: 1, frac: 0 }) === null && tripPoint(trip, null) === null, 'tripPoint null');
  const copy = tripPoint(trip, { state: PositionState.AT, seq: 2, frac: 0 })!;
  copy[0] = 0;
  assert(nearLL(tripPoint(trip, { state: PositionState.AT, seq: 2, frac: 0 }), [7.41, 46.95]), 'cached path immutable');
  const alt = { ...trip, path: pathOf([[7.5, 46.9], [7.6, 46.9]]), pathAt: [0, 1, 1] };
  assert(nearLL(tripPoint(alt, { state: PositionState.AT, seq: 2, frac: 0 }), [7.6, 46.9]), 'new path decoded');
  assert(legNow([null, 2000, 5000], 1000) === 0 && legNow([null, 2000, 5000], 3000) === 1, 'legNow 0..1');
  assert(legNow([null, 2000, 5000], 6000) === 2 && legNow([null, null], 9e9) === 0, 'legNow 2..fallback');
});

// ─── Single-flight box fetch (oneAtATime) ───────────────────────────────────
group('Single-flight box fetch');
await testAsync('pan queueing, duplicate poll skip, superseding, drop, and error recovery', async () => {
  const tick = () => new Promise((r) => setTimeout(r, 0));
  const setup = () => {
    let req = 1, open = 0, most = 0;
    const started: string[] = [], waiting: (() => void)[] = [];
    const fetch = oneAtATime(async (box: string) => {
      started.push(box);
      open++;
      most = Math.max(most, open);
      await new Promise<void>((r) => waiting.push(r));
      open--;
    }, (id) => id === req);
    return {
      fetch, started,
      answer: async () => {
        waiting.shift()?.();
        await tick();
        await tick();
      },
      most: () => most,
      setReq: (n: number) => { req = n; },
    };
  };
  const t1 = setup();
  t1.fetch('A', 1);
  t1.setReq(2);
  t1.fetch('B', 2);
  eq(t1.started.join(), 'A');
  await t1.answer();
  eq(t1.started.join(), 'A,B');
  await t1.answer();
  eq(t1.most(), 1);

  const t2 = setup();
  t2.fetch('A', 1);
  t2.fetch('A', 1);
  await t2.answer();
  eq(t2.started.join(), 'A');

  const t3 = setup();
  t3.fetch('A', 1);
  t3.setReq(2);
  t3.fetch('B', 2);
  t3.setReq(3);
  t3.fetch('C', 3);
  await t3.answer();
  eq(t3.started.join(), 'A,C');
  await t3.answer();
  eq(t3.started.join(), 'A,C');

  const t4 = setup();
  t4.fetch('A', 1);
  t4.fetch('B', 2);
  t4.setReq(5);
  await t4.answer();
  eq(t4.started.join(), 'A');
  t4.fetch('D', 5);
  eq(t4.started.join(), 'A,D');
  await t4.answer();

  let n = 0;
  const fErr = oneAtATime(async (box: string) => {
    n++;
    if (box === 'A') throw new Error('down');
  }, () => true);
  await fErr('A', 1).catch(() => {});
  await fErr('B', 2);
  eq(n, 2);

  const seen: string[] = [];
  let fail!: (e: Error) => void;
  const fErr2 = oneAtATime(async (box: string) => {
    seen.push(box);
    if (box === 'A') await new Promise((_, no) => { fail = no; });
  }, () => true);
  const a = fErr2('A', 1).catch(() => {});
  fErr2('B', 2);
  fail(new Error('down'));
  await a;
  await tick();
  eq(seen.join(), 'A,B');
});

// ─── Line colors, modes & alight buzz ───────────────────────────────────────
group('Line colors, category modes & alight buzz');
test('line colors, contrast invariants, categoryMode & buzz', () => {
  const hue = (hex: string) => {
    const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
    if (Math.max(r, g, b) - Math.min(r, g, b) < 30) return Math.max(r, g, b) < 90 ? 'black' : Math.min(r, g, b) > 200 ? 'white' : 'grey';
    if (r > 200 && g > 150 && b < 110) return 'yellow';
    if (r > 180 && g < 90 && b < 90) return 'red';
    if (b > 150 && r < 80) return 'blue';
    if (r > 180 && b > 100 && g < 150) return 'pink';
    return 'other';
  };
  const BERN = 'Städtische Verkehrsbetriebe Bern', ZURICH = 'Verkehrsbetriebe Zürich INFO+';
  const tram = (op: string, n: string) => lineColorOf(op, ['T' + n, n], 'plain');
  const bus = (op: string, n: string) => lineColorOf(op, ['B' + n, n], 'plain');
  for (const [op, n, h] of [
    [BERN, '9', 'yellow'], [BERN, '6', 'blue'], [BERN, '7', 'red'],
    [BERN, '8', 'pink'], [ZURICH, '10', 'pink'], [ZURICH, '7', 'black'],
  ] as const) {
    eq(hue(tram(op, n).bg), h);
  }
  assert(tram(BERN, '9').bg !== tram(ZURICH, '9').bg && tram('  städtische verkehrsbetriebe BERN ', '09').bg === tram(BERN, '9').bg, 'operator normalization');
  assert(lineColorOf('BLS AG (bls)', ['S1', '1'], 'plain').bg !== lineColorOf(null, [], 'plain').bg, 'BLS S1');
  eq(hue(lineColorOf('PostAuto AG', ['B99999', '99999'], 'plain').bg), 'yellow');
  assert(bus(BERN, '19').bg === bus(BERN, '20').bg && bus(BERN, '19') !== bus('Nobody AG', '1'), 'Bern 19/20');
  assert(hue(bus('Verkehrsbetriebe Luzern AG', '1').bg) === 'red' && hue(bus('Autolinee FART', '3').bg) === 'yellow', 'Luzern & FART');
  assert(bus('STI Bus AG', '1') !== bus('Nobody AG', '1') && bus('Bus und Service AG (Chur)', '3') !== bus('Nobody AG', '1'), 'Thun & Chur');
  assert(bus(BERN, 'M71').fg !== '#FFFFFF' && bus(BERN, 'M71').fg !== '#14161A', 'Moonliner text');

  const SBB = 'Schweizerische Bundesbahnen SBB';
  const s3 = (to?: string) => lineColorOf(SBB, ['S3', '3'], 'plain', to);
  assert(s3('Wetzikon ZH') !== s3('Laufen') && s3('Laufen') !== s3('Brunnen') && s3('Brunnen') !== s3('Wetzikon ZH'), 'SBB S3 regions');
  assert(s3('Wetzikon ZH') === s3('Bülach') && s3('Laufen') === s3('Olten') && s3('Nowhere | Laufen') === s3('Laufen'), 'S3 directions & split');
  assert(
    hue(s3().bg) === 'grey' && hue(s3('Nowhere').bg) === 'grey'
      && lineColorOf(BERN, ['T9', '9'], 'plain', 'Wabern, Tram-Endstation') === tram(BERN, '9'),
    'S3 unknown & unique',
  );
  const plain = lineColorOf('Nobody AG', ['B1', '1'], 'plain'), sbb = lineColorOf(SBB, [], 'sbb');
  assert(
    hue(plain.bg) === 'grey' && hue(sbb.bg) === 'red' && sbb.fg === '#FFFFFF'
      && lineColorOf(BERN, ['T999', '999'], 'plain') === plain
      && lineColorOf(null, ['9'], 'plain') === plain && lineColorOf('', [], 'plain') === plain,
    'fallbacks',
  );

  const NIGHT = '#16191E', all = new Set<string>();
  let places = 0;
  for (const op of Object.values(LINE_COLOR_DATA)) {
    for (const v of Object.values(op)) {
      for (const line of v.split('|')) {
        const [colour, to] = line.split('@');
        all.add(colour);
        if (line.includes('@')) places += to ? to.split(';').filter(Boolean).length : -1e9;
      }
    }
  }
  assert(
    all.size > 200 && places > 0 && [...all].every((v) => /^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(v))
      && Object.keys(LINE_COLOR_DATA).every((op) => op === op.toLowerCase().trim()),
    'LINE_COLOR_DATA schema',
  );
  const colours = [...all].map((v) => {
    const [bg, text] = v.split(' ');
    return colorsOf('#' + bg, text ? '#' + text : null);
  });
  colours.push(colorsOf('#FFFFFF'), colorsOf('#000000'), colorsOf('#FFFF00'), colorsOf(NIGHT), plain, sbb);
  assert(
    colours.every((c) =>
      contrast(c.bg, c.fg) >= 3 && contrast(c.line, '#FFFFFF') >= 1.25 && contrast(c.dline, NIGHT) >= 2
      && (contrast(c.bg, '#FFFFFF') >= 1.25 || !!c.edge) && (contrast(c.bg, NIGHT) >= 1.6 || !!c.dedge)),
    'contrast & outlines',
  );
  const white = colorsOf('#FFFFFF'), black = colorsOf('#000000'), yellow = colorsOf('#FDC210');
  assert(white.fg === '#14161A' && white.line === '#14161A' && white.dline === '#FFFFFF' && !!white.edge && !white.dedge, 'white');
  assert(black.fg === '#FFFFFF' && black.line === '#000000' && black.dline === '#FFFFFF' && !black.edge && !!black.dedge, 'black');
  assert(yellow.line === '#FDC210' && yellow.dline === '#FDC210' && yellow.fg === '#14161A' && !yellow.edge && !yellow.dedge, 'yellow');
  assert(colorsOf('#FFF9D1', '#370033').fg === '#370033' && colorsOf('#FFF9D1', '#FFFFFF').fg === '#14161A', 'custom text contrast');

  for (const c of ['IC', 'ic', 'RJ', 'RJX', 'GEX', 'BEX', 'VAE', 'S']) eq(categoryMode(c), 'train');
  for (const [c, m] of [['T', 'tram'], ['BAT', 'boat'], ['FUN', 'cable'], ['B', 'bus'], [null, 'bus']] as const) eq(categoryMode(c), m);

  // alight-buzz
  const buzzTrip = {};
  assert(
    !buzzDue(buzzTrip, '1|IC 8|Zürich HB', false, true) && buzzDue(buzzTrip, '1|IC 8|Zürich HB', true, true)
      && !buzzDue(buzzTrip, '1|IC 8|Zürich HB', true, true) && buzzDue(buzzTrip, '3|S 1|Zug', true, true)
      && !buzzDue(buzzTrip, '5|Bus 31|Bahnhof', true, false) && buzzDue({}, '1|IC 8|Zürich HB', true, true),
    'buzzDue rules',
  );
  const calls: unknown[] = [], nativeCalls: unknown[] = [];
  const g = globalThis as unknown as { Capacitor?: unknown; document?: unknown };
  try {
    Object.defineProperty(globalThis, 'navigator', {
      value: {
        vibrate: (p: unknown) => {
          calls.push(p);
          return true;
        },
      },
      configurable: true,
    });
    assert(buzzAtStop({}, 'a', true, true) && calls.length === 1 && calls[0] === BUZZ, 'vibrate');
    Object.defineProperty(globalThis, 'navigator', { value: {}, configurable: true });
    eq(buzzAtStop({}, 'a', true, true), false);
    Object.defineProperty(globalThis, 'navigator', { value: { vibrate: () => false }, configurable: true });
    g.Capacitor = {
      Plugins: {
        AppBridge: {
          vibrate: (o: unknown) => {
            nativeCalls.push(o);
            return Promise.resolve();
          },
        },
      },
    };
    assert(buzzAtStop({}, 'b', true, true) && nativeCalls.length === 1, 'AppBridge fallback');
    Object.defineProperty(globalThis, 'document', { value: { visibilityState: 'hidden' }, configurable: true });
    assert(buzzAtStop({}, 'c', true, true) === false && nativeCalls.length === 1, 'no native buzz while hidden');
  } finally {
    delete g.document;
    delete g.Capacitor;
  }
});

check(true, 'live transit suite complete');
finish('live_transit');
