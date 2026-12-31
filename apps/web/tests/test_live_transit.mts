import * as Feed from '../src/feed-wire.ts';
// Live transit tests: ride detection, live vehicle glide/layout/roads/tunnels/MVT, GPS filter, vehicle picker, single-flight fetch, line colors & alight buzz.
import { create } from '@bufbuild/protobuf';
import { RIDE_DETECT, type RideCandidate } from '../src/app/ride-detect.ts';
import { loadRules, type Rules } from '../src/rules.ts';
import {
  KANTE_LIVE,
  VehicleFleet,
  groupLines,
  legNow,
  lengthOf,
  lineMatches,
  lineQuery,
  makeOf,
  nearestVehicle,
  oneAtATime,
  repaintDue,
  tripPoint,
  type LayoutVehicle,
} from '../src/live.ts';
import { DrawnLines, railBridges, tileLines } from '../src/live-lines.ts';
import { RoadsAhead, type RoadView } from '../src/roads.ts';
import { GpsFilter, speedOf } from '../src/gps-filter.ts';
import { categoryMode, colorsOf, contrast, lineColorOf, routeColors } from '../src/line-colors.ts';
import { readFileSync } from 'node:fs';
const LINE_COLOR_DATA: Record<string, Record<string, string>> = JSON.parse(
  readFileSync(new URL('../../../engine/rust/crates/line/src/line-colors.json', import.meta.url), 'utf8'),
);
import { BUZZ, buzzAtStop, buzzDue } from '../src/announce.ts';
import { cumKm, distKm, mercX, mercY } from '../src/geo.ts';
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
  deepEq,
  eq,
  finish,
  lineTile,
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
  withRules,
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
await testAsync('one local batch keeps fix and trip indices', async () => {
  withRules();
  const rules = await loadRules();
  const calls: string[] = [];
  const ask: Rules = (crate, request) => {
    calls.push(crate);
    return rules(crate, request);
  };
  const t = 1_800_000_000,
    north = (km: number): LngLat => [7.4, 46.95 + km / 111.195],
    fixes = [0, 10, 20, 30, 40, 50, 60].map((s) => ({ t: (t + s) * 1000, ll: north(s / 100), acc: 5 })),
    now = fixes.at(-1)!.t;
  const path = [north(0), north(1)];
  const later: RideCandidate = {
    key: 'later',
    live: false,
    planned: true,
    cancelled: false,
    path,
    stops: [
      { seq: 4, km: 0, arr: null, dep: t + 600 },
      { seq: 7, km: 1, arr: t + 700, dep: null },
    ],
  };
  const call = { skipped: false, station: '' };
  const nearby: RideCandidate = {
    key: 'now',
    live: true,
    trip: {
      line: '',
      cancelled: false,
      path: encodePath(path),
      pathAt: [0, 1],
      calls: [
        { ...call, seq: 4, dep: t, ll: path[0] },
        { ...call, seq: 7, arr: t + 100, ll: path[1] },
      ],
    },
  };
  const cands = [later, nearby];
  const found = RIDE_DETECT.detect(ask, fixes.toReversed(), now, cands);
  eq(calls, ['ride']);
  eq(found?.win, fixes);
  assert(found?.decision.kind === 'ride' && found.decision.index === 1);
  eq(RIDE_DETECT.rank(ask, fixes, cands, now, north(2))?.ranked[0]?.index, 1);
  eq(RIDE_DETECT.snapshot(ask, fixes, cands[1], now)?.match.nextSeq, 7);
  eq(calls, ['ride', 'ride', 'ride']);
});

group('Local vehicle feed');
await testAsync(
  'public views use snapshots, private views read cached files and hidden or offline views stop',
  async () => {
    const rules = await loadRules();
    const select = (publicView: boolean, connected = true, active = true) =>
      Feed.select(rules, { publicView, connected, active, current: 'poll' });
    deepEq(select(true), { mode: 'poll', cancel: false });
    deepEq(select(false), { mode: 'cached', cancel: true });
    deepEq(select(true, false), { mode: 'stop', cancel: true });
    deepEq(select(true, true, false), { mode: 'stop', cancel: true });
    const poll = (ok: boolean, empty = false) => Feed.poll(rules, { failures: 0, ok, empty });
    eq(poll(true).waitMs, 15000);
    assert(poll(false).waitMs < 15000 && poll(true, true).waitMs < 15000);
  },
);

group('Live vehicles: glide, layout, roads & vector tiles');
/** One vehicle alone on a map, `now` s in, and the line it would cover, its middle at the share `f` of its way. */
function alone(v: Partial<LayoutVehicle>, now: number) {
  const fleet = new VehicleFleet<LayoutVehicle>(),
    one = { tripId: 'one', serviceDate: 'd', line: { mode: Mode.TRAM }, t: 0, ...v } as LayoutVehicle;
  const { placed } = fleet.frame([one], now, 0, { zoom: 17 });
  return { at: placed[0]?.at, line: (f: number, len: number) => fleet.line('one|d', f, len) };
}
test('glide, places on a way, and the line a vehicle covers', () => {
  const { glide, decodePolyline } = KANTE_LIVE;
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
  const enc = '_~n}G_cll@?qzAo}@?',
    pts = decodePolyline(enc),
    v = { from: C(pts[0]), to: C(pts[2]), dep: 1000, arr: 1100, way: way(enc), frac: 0.25, t: 1000 };
  const mid = alone({ ...v, frac: 0.5 }, 1000).at,
    q = alone({ ...v, frac: 0.75, way: way('_~n}Gq~nl@o}@?', { span: [0.5, 1] }) }, 1000).at;
  const polyLen = (ps: LngLat[]) => ps.slice(1).reduce((acc, p, k) => acc + distM(ps[k], p), 0);
  const tramV = { from: C(A), to: C(CC), dep: 0, arr: 100, way: way(enc), line: { mode: Mode.TRAM } },
    { line } = alone(tramV, 0),
    bMid = line(0.5, 40)!,
    b0 = line(0, 40)!;
  assert(
    pts.length === 3 &&
      Math.abs(pts[1][0] - pts[0][0] - 0.01465) < 1e-6 &&
      Math.abs(mid[0] - pts[1][0]) < 2e-4 &&
      Math.abs(mid[1] - pts[1][1]) < 2e-4 &&
      Math.abs(q[1] - (pts[1][1] + pts[2][1]) / 2) < 2e-4 &&
      Math.abs(polyLen(bMid) - 40) < 0.5 &&
      bMid.length === 3 &&
      Math.abs(polyLen(b0) - 40) < 0.5 &&
      b0[0][0] < 7.44,
  );
});

test('an unlocated answer leaves other vehicles in the batch at their own positions', () => {
  const fleet = new VehicleFleet<LayoutVehicle>(),
    base = { serviceDate: 'd', line: { mode: Mode.TRAM }, dep: 0, arr: 100, t: 0 },
    from = C([7.44, 46.95]),
    to = C([7.45, 46.95]);
  fleet.frame(
    [
      { ...base, tripId: 'moving', from, to },
      { ...base, tripId: 'missing' },
      { ...base, tripId: 'standing', point: to },
    ],
    50,
    0,
    { zoom: 17 },
  );
  const shown = fleet.shown();
  eq(Object.keys(shown).length, 2);
  near(shown['moving|d'].f, 0.5, 1e-9);
  near(shown['standing|d'].at[1], 7.45, 1e-9);
});

test("a train's tunnels are the shared rules', and its bridges the map's", () => {
  // The S6 comes up out of its tunnel at Stadelhofen.
  const path = '}ra`Heffs@_@R_Av@}@fA}@|Ao@~AaB`G]vAaArFgAnHUnA]pA_@hAc@bAc@z@',
    pts = KANTE_LIVE.decodePolyline(path),
    cum = cumKm(pts),
    total = cum.at(-1)!,
    train = (frac: number, more: Partial<LayoutVehicle> = {}): LayoutVehicle => ({
      ...{ tripId: 's6', serviceDate: 'd', t: 0, dep: 0, arr: 1000, nextSeq: 1, frac },
      ...{ from: C(pts[0]), to: C(pts.at(-1)!), way: { path } as LayoutVehicle['way'] },
      ...{ line: { mode: Mode.RAIL, name: 'S6', category: 'S', operator: 'SBB' }, ...more },
    });
  const at = (frac: number, more = {}) => {
    const fleet = new VehicleFleet<LayoutVehicle>();
    fleet.depths = true;
    // (one that was not measured on this hop goes by its times)
    return fleet.frame([train(frac, more)], 1000 * frac, 0, { zoom: 17, box: [8.4, 47.3, 8.7, 47.5] }).placed[0];
  };
  const km = Array.from({ length: 60 }, (_, i) => (total * i) / 59),
    flat = { cum: km, tunnel: new Uint8Array(60), complete: true };
  // (a bridge of the map's over the whole way: where the tunnel is there is none)
  for (const [find, open] of [
    [null, null],
    [() => flat, null],
    [() => ({ ...flat, tunnel: new Uint8Array(60).fill(2) }), 'bridge'],
  ] as const) {
    KANTE_LIVE.setRailBridges(find);
    let [under, half, out] = [0, 0, 0];
    for (let i = 1; i < 20; i++) {
      const P = at(i / 20),
        n = P.tunnel.filter(Boolean).length;
      eq(P.tunnel.length, P.cars!.length);
      n === P.cars!.length ? under++ : n ? half++ : out++;
      for (const [j, is] of P.tunnel.entries()) {
        const spots = [P.ends?.[2 * j], P.ends?.[2 * j + 1]];
        if (is) assert(spots.some((s) => s && !s.bridge));
        else assert(spots.some((s) => (open ? s?.bridge : !s)));
      }
    }
    assert(under > 0 && half > 0 && out > 0, `${[under, half, out]}`);
  }
  KANTE_LIVE.setRailBridges(null);
  const street = { line: { mode: Mode.BUS, name: '31', category: 'B' } };
  assert(at(0.8, { tripId: 'bus', ...street }).tunnel.every((x) => !x));
});

test('tram makes, stop bars, queueing, answers, road snapping, tunnels & MVT tiles', () => {
  const O: LngLat = [7.44, 46.95],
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
    for (const missed of ['inbound', 'outbound']) {
      const A = at(-200, 0),
        B = at(0, 0),
        D = at(200, 0),
        off = at(3.79, 0),
        fleet = new VehicleFleet<LayoutVehicle>();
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
        const cars = fleet.frame([rec], ms / 1000, ms / 1000, { zoom: 17 }).placed[0].cars!,
          mid = (cars[0][0][0] + cars.at(-1)![1][0]) / 2;
        if (Number.isFinite(prev)) maxStep = Math.max(maxStep, (mid - prev) * KX);
        [forward, prev] = [forward && mid >= prev - 0.05 / KX, mid];
      }
      assert(forward && maxStep < 1, `${missed} off bar`);
      KANTE_LIVE.setTramMarks(null);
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
    const fleet = new VehicleFleet<LayoutVehicle>();
    let lastFront: LngLat | null = null,
      qBack = 0,
      gap = Infinity;
    for (let ms = 0; ms < 70000; ms += 50) {
      const tt = ms / 1000,
        list = [first, second(Math.min(60, tt))];
      const { placed } = fleet.frame(list, tt, tt, { zoom: 17 }),
        front = placed.find((x) => x.k === 'b|d')!.cars!.at(-1)![1];
      if (lastFront && front[0] < lastFront[0]) qBack = Math.max(qBack, distM(front, lastFront));
      [lastFront, gap] = [
        front,
        tt > 50 ? Math.min(gap, (placed.find((x) => x.k === 'a|d')!.cars![0][0][0] - front[0]) * KX) : gap,
      ];
    }
    const list3 = (['x', 'y', 'z'] as const).map((k, i) => lv(k, (i + 1) * 30, { behind: we([P, S]) }));
    const pl3 = new VehicleFleet<LayoutVehicle>().frame(list3, 0, 0, { zoom: 17 }).placed;
    const xs = ['x', 'y', 'z']
      .map((k) => ((c) => (c[0][0][0] + c.at(-1)![1][0]) / 2)(pl3.find((x) => x.k === k + '|d')!.cars!))
      .sort((a, b) => b - a);
    const asked = new VehicleFleet<LayoutVehicle>(),
      c = { ...second(10), tripId: 'c' },
      answer = (time: number, ...vs: LayoutVehicle[]) =>
        ((got) => got && [got.show, got.keep])(
          asked.answer({ scope: 'all', time, clock: time, at: S, rows: vs.map((v) => ({ v })) }),
        );
    deepEq(answer(10, second(10), c), [[0, 1], []]);
    asked.frame([second(10), c], 10, 10, { zoom: 17 });
    deepEq(answer(25, second(10)), [[0], ['c|d']]);
    eq(answer(20, c), null, 'a later one was here before');
    answer(40, second(10));
    deepEq(answer(55, second(10)), [[0], []]);
    assert(qBack < 0.01 && gap > 0 && (xs[0] - xs[1]) * KX > 39.5 && (xs[1] - xs[2]) * KX > 39.5, 'braking & queue');
  } finally {
    KANTE_LIVE.setTramMarks(null);
  }
  const rd = (cls: string, pts: LngLat[], tunnel = false, bridge = false) => ({ cls, tunnel, bridge, pts });
  const rails = new DrawnLines(),
    short = new DrawnLines(),
    raw = [at(0, 0), at(198, 0), at(198, 150)],
    E = at(198, 150),
    bus = { mode: Mode.BUS, name: '12', category: 'B' };
  const arrBus = { from: C(at(0, 0)), to: C(E), dep: 0, arr: 60, nextSeq: 9, frac: 1, t: 60, way: we(raw), line: bus };
  const buses = new VehicleFleet<LayoutVehicle>(),
    busAt = (v: Partial<LayoutVehicle>, now: number) =>
      buses.frame([{ tripId: 'bus', serviceDate: 'd', t: 60, ...v } as LayoutVehicle], now, now, { zoom: 17 }).placed[0]
        .cars!;
  const b1 = busAt(arrBus, 60).at(-1)!,
    b2 = busAt({ from: C(E), to: C(E), dep: 60, arr: 60, nextSeq: 9, point: C(E), line: bus }, 61).at(-1)!;
  const piece = (from: number, to: number, t = false, b = false) => rd('rail', [at(from, 1), at(to, 1)], t, b);
  rails.add('t', [piece(-50, 200), piece(200, 400, false, true), piece(400, 600), piece(600, 850, true)]);
  short.add('t', [piece(-50, 100), piece(100, 120, false, true), piece(120, 250)]);
  const rt = railBridges([at(0, 0), at(800, 0)], rails),
    s2 = railBridges([at(0, 0), at(200, 0)], short);
  const lvl = (r: typeof rt, a: number, b: number) =>
    [...r.tunnel].filter((_, k) => r.cum[k] * 1000 > a && r.cum[k] * 1000 < b);
  const mvt = lineTile([
      {
        class: 'rail',
        pts: [
          [100, 100],
          [200, 4196],
        ],
      },
    ]),
    ls = tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['rail']));
  const whole = tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['rail']), false);
  assert(
    distM(b1[1], E) < 0.6 &&
      distM(b2[1], b1[1]) < 0.6 &&
      lvl(rt, 220, 380).every((x) => x === 2) &&
      lvl(rt, 0, 180).every((x) => x === 0) &&
      lvl(rt, 420, 580).every((x) => x === 0) &&
      lvl(rt, 620, 780).every((x) => x === 0) &&
      lvl(s2, 102, 118).every((x) => x === 2) &&
      ls.length === 1 &&
      ls[0].cls === 'rail' &&
      ls[0].pts.length === 2 &&
      distM(ls[0].pts[0], ls[0].pts[1]) < distM(whole[0].pts[0], whole[0].pts[1]) - 30 &&
      tileLines(mvt, 14, 8530, 5766, 'transportation', new Set(['primary'])).length === 0,
  );
});

test('the rails held go with their tiles', () => {
  const rail = (lat: number) => [
      {
        cls: 'rail',
        tunnel: true,
        bridge: false,
        pts: [
          [7.4, lat],
          [7.402, lat],
        ] as LngLat[],
      },
    ],
    all = new DrawnLines();
  all.add('a', rail(46.95));
  all.add('b', rail(46.96));
  const kept = all.without(['a', 'c']),
    under = (lat: number, d = kept) => d.tunnelAt([7.401, lat], [7.4, lat], [7.402, lat]);
  assert(
    kept.size === 1 && [...kept.tiles.keys()].join() === 'b' && under(46.96) && !under(46.95) && under(46.95, all),
    'without() leaves out the lines of the tiles named',
  );
});

/** A street from west to east with a bridge in its middle, in one tile, and a bus's way 2 m south of it. */
function street() {
  const tile = [8530, 5766] as const,
    n = 2 ** 14,
    at = (x: number, y: number): LngLat => [
      ((tile[0] + x / 4096) / n) * 360 - 180,
      (Math.atan(Math.sinh(Math.PI * (1 - (2 * (tile[1] + y / 4096)) / n))) * 180) / Math.PI,
    ],
    centre = at(2048, 2048),
    m = distM(at(2048, 2048), at(2048, 2049)),
    pts = (from: number, to: number): [number, number][] => [
      [from, 2048],
      [to, 2048],
    ],
    file = lineTile([
      { class: 'secondary', pts: pts(0, 2048) },
      { class: 'secondary', brunnel: 'bridge', pts: pts(2048, 2200) },
      { class: 'secondary', pts: pts(2200, 4096) },
    ]);
  assert(Math.floor(mercX(centre[0]) * n) === tile[0] && Math.floor(mercY(centre[1]) * n) === tile[1]);
  const path = [at(1500, 2048 + 2 / m), at(2600, 2048 + 2 / m)],
    bus = {
      tripId: 'bus',
      serviceDate: 'd',
      line: { mode: Mode.BUS },
      from: C(path[0]),
      to: C(path[1]),
      dep: 0,
      arr: 100,
      nextSeq: 2,
      frac: 0.5,
      t: 50,
      way: way(encodePath(path, HOP_PRECISION)),
    } as unknown as LayoutVehicle,
    view: RoadView = {
      zoom: 17,
      tilted: false,
      box: [centre[0] - 0.002, centre[1] - 0.002, centre[0] + 0.002, centre[1] + 0.002],
      at: centre,
      public: true,
      dear: false,
    };
  return { tile, file, bus, view, south: (p: LngLat) => (centre[1] - p[1]) * 111195 };
}
/** A page that brings the fleet its roads, and what it asks the network for. */
function roadPage(view: RoadView, file: (address: string) => Uint8Array | null, rules: Rules) {
  const asked: string[] = [],
    timers: { ms: number; run: () => void }[] = [],
    fleet = new VehicleFleet<LayoutVehicle>();
  let clock = 1000;
  const roads = new RoadsAhead(
    {
      rules: () => rules,
      rulesUrl: () => '',
      now: () => clock,
      later: (ms, run) => void (ms ? timers.push({ ms, run }) : queueMicrotask(run)),
      post: () => false,
      view: () => view,
      laid: nothing,
    },
    undefined,
    async (address) => {
      asked.push(address);
      const f = file(address);
      return new Response(f as Uint8Array<ArrayBuffer> | null, { status: f ? 200 : 503 });
    },
  );
  return {
    asked,
    timers,
    fleet,
    look: () => roads.look(),
    drop: () => rules('roads', { forget: null }),
    see(list: LayoutVehicle[], at: number) {
      clock = at;
      const got = fleet.frame(list, 50, at, { zoom: 17, roads: true });
      if (got.lay) roads.look(), roads.lay();
      return got.placed;
    },
  };
}
await testAsync('a bus waits for the road under it, and drives on the right of it', async () => {
  const { tile, file, bus, view, south } = street(),
    rules = await loadRules(),
    page = roadPage(view, (a) => (a.endsWith(`/14/${tile.join('/')}.pbf`) ? file : new Uint8Array()), rules);
  page.drop();
  page.look();
  eq(page.see([bus], 1000).length, 0, 'not before its road is known');
  for (let i = 0; i < 20; i++) await tick();
  page.see([bus], 1000.1);
  for (let i = 0; i < 5; i++) await tick();
  page.fleet.depths = true;
  const [placed] = page.see([bus], 1000.2);
  assert(
    placed.ends?.some((e) => e?.bridge),
    'and knows of its bridge',
  );
  // (its way is 2 m south of the middle of the street, where its lane is not)
  near(south(placed.at), 1, 0.15, 'on the right-hand lane');
  assert(page.asked.every((a) => a.startsWith('https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/')));
  page.look();
  eq(page.asked.length, new Set(page.asked).size, 'each tile once');
});
await testAsync(
  'without the tiles a bus goes along its way as it was sent, and the network is asked again later',
  async () => {
    const { bus, view, south } = street(),
      other = { ...bus, tripId: 'other', way: { ...bus.way!, path: `${bus.way!.path}??` } } as LayoutVehicle,
      page = roadPage(view, () => null, await loadRules());
    page.drop();
    page.look();
    eq(page.see([other], 2000).length, 0);
    for (let i = 0; i < 20; i++) await tick();
    page.see([other], 2000.1);
    for (let i = 0; i < 5; i++) await tick();
    // (a way is sent to five decimals: half a metre)
    near(south(page.see([other], 2000.2)[0].at), 2, 0.6);
    eq([...new Set(page.timers.map((t) => t.ms))], [20000]);
  },
);
for (const [n, why, limits] of [
  [1, 'while the map may tell where somebody is', { public: false }],
  [2, 'offline, or when data is to be saved', { dear: true }],
] as const)
  await testAsync(`${why}, only the tiles the map has itself are read`, async () => {
    const { tile, file, bus, view, south } = street(),
      path = bus.way!.path + '????'.repeat(n),
      third = { ...bus, tripId: `third ${n}`, way: { ...bus.way!, path } } as LayoutVehicle,
      page = roadPage({ ...view, ...limits }, () => file, await loadRules());
    const has = {
      match: async (a: string) => (a.endsWith(`${tile.join('/')}.pbf`) ? new Response(file) : undefined),
    };
    page.drop();
    await withGlobals({ caches: has }, async () => {
      page.look();
      page.see([third], 3000);
      for (let i = 0; i < 20; i++) await tick();
      page.see([third], 3000.1);
      for (let i = 0; i < 5; i++) await tick();
    });
    near(south(page.see([third], 3000.2)[0].at), 1, 0.15);
    eq(page.asked, [], 'nothing from the network');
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
      floorOk &&= r.acc >= 8 && r.acc <= 70 + 1e-9;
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
    prevNav = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  const setNav = (value: unknown) => Object.defineProperty(globalThis, 'navigator', { value, configurable: true });
  try {
    setNav({ vibrate: (p: unknown) => (calls.push(p), true) });
    assert(buzzAtStop({}, 'a', true, true) && calls.length === 1 && calls[0] === BUZZ, 'vibrate');
    setNav({});
    eq(buzzAtStop({}, 'a', true, true), false);
    setNav({ vibrate: () => false });
    eq(buzzAtStop({}, 'b', true, true), false);
    setNav({ vibrate: (p: unknown) => (calls.push(p), true) });
    withGlobals({ document: { visibilityState: 'hidden' } }, () =>
      assert(!buzzAtStop({}, 'c', true, true) && calls.length === 1, 'no vibration in a hidden tab'),
    );
  } finally {
    if (prevNav) Object.defineProperty(globalThis, 'navigator', prevNav);
  }
});
check(true, 'live transit suite complete');
finish('live_transit');
