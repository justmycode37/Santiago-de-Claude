// The vehicle the traveller sits in (src/own.ts, with the rules from Rust), on a made-up tram: found, drawn where the phone is, its times, and off it again.
//   node --experimental-test-module-mocks apps/web/tests/test_own.mts
import { LiveState, Mode, decodePath, encodePath, type StopCall, type Trip } from '../src/kante-api.ts';
import type * as wire from '../src/own-wire.ts';
import {
  C,
  SRC_URL,
  assert,
  callAt,
  eq,
  finish,
  group,
  loadMod,
  near,
  quayAt,
  test,
  testAsync,
  way,
  withRules,
  east,
} from './test-util.mts';

const { OwnVehicle, tripKey } = await loadMod('own.ts', SRC_URL);
const { VehicleFleet } = await loadMod('live.ts', SRC_URL);
const { loadRules, rulesNow } = await loadMod('rules.ts', SRC_URL);
withRules();
await loadRules();

const ZERO: LngLat = [7.44, 46.95],
  DAY = '2026-12-29',
  /** Three stops 900 m apart: it leaves the first at 4600 by the engine's clock, an hour ahead of the phone's. */
  STOPS = [0, 900, 1800].map((m) => east(ZERO, m)),
  LINE = { $typeName: 'kante.v1.Line' as const, name: '9', category: 'T', mode: Mode.TRAM, operator: '' };
const calls = (): StopCall[] =>
  STOPS.map((p, k) =>
    callAt(k, quayAt(`q${k}`, p, ''), k ? 4600 + 120 * k - 20 : undefined, k < 2 ? 4600 + 120 * k : undefined),
  );
const trip = () =>
  ({
    tripId: 'a',
    serviceDate: DAY,
    line: LINE,
    calls: calls(),
    path: encodePath(STOPS),
    pathAt: [0, 1, 2],
    liveInfo: { state: LiveState.PREDICTED },
  }) as unknown as Trip;
const ride = () => {
  const [from, mid, to] = calls();
  return {
    legs: [
      {
        tripId: 'a',
        serviceDate: DAY,
        line: LINE,
        from,
        to,
        intermediate: [mid],
        path: encodePath(STOPS),
        pathAt: [0, 1, 2],
      },
    ],
  };
};
const hop = (id: string, k: number, side = 0) => ({
  tripId: id,
  serviceDate: DAY,
  line: LINE,
  headsign: '',
  from: C([STOPS[k - 1][0], STOPS[k - 1][1] + side]),
  to: C([STOPS[k][0], STOPS[k][1] + side]),
  dep: 4600 + 120 * (k - 1),
  arr: 4580 + 120 * k,
  nextSeq: k,
  way: way(
    encodePath(
      [STOPS[k - 1], STOPS[k]].map((p) => [p[0], p[1] + side]),
      5,
    ),
  ),
});

let device = 900;
const own = () => {
  device = 900;
  return new OwnVehicle(rulesNow, () => ({ engine: device + 3600, device }));
};
type Own = ReturnType<typeof own>;
/** They stand at the first stop, and go off at 1000: ten m/s after ten seconds. `seconds` of it. */
function go(o: Own, seconds: number, each = (_t: number, _metres: number) => {}) {
  let metres = 0;
  for (device = 960; device < 1000 + seconds; device++) {
    const speed = Math.min(10, Math.max(0, device - 1000));
    metres += speed;
    o.fix({ ll: east(ZERO, metres), acc: 6, t: device * 1000, speed, course: 90 }, {}, null);
    each(device, metres);
  }
  device--;
  return metres;
}
const known = (o: Own) =>
  o.know(
    [hop('a', 1), hop('b', 1, 0.0003)],
    () => 40,
    () => true,
  );

group('The vehicle they sit in');
test('on the ride of their journey: seconds after it leaves, and drawn where the phone is', () => {
  const o = own();
  o.follow(o.planOf(ride(), 0, trip(), 40));
  let since: number | null = null;
  const metres = go(o, 50, (t) => {
    if (t === 960) known(o);
    if (o.status?.id) since ??= t;
  });
  eq(o.status?.id, `a|${DAY}`);
  assert(since! < 1012, `known at ${since}`);
  const on = o.show()!,
    v = hop('a', 1),
    drawn = o.drawn(v, on)!,
    fleet = new VehicleFleet();
  // (the map takes it as it is, whatever its times say, and holds it back for nobody)
  fleet.own = (v: ReturnType<typeof hop>) => o.drawn(v, on);
  fleet.frame([v, hop('b', 1)], 4600, 0, { zoom: 14 });
  const shown = fleet.shown();
  near((shown[`a|${DAY}`].at[1] - ZERO[0]) / (east(ZERO, 1)[0] - ZERO[0]), metres, 25, 'the middle of the tram');
  eq(drawn.rec.nextSeq, 1);
  eq(o.drawn(hop('b', 1), on), null, 'not another one');
  assert(shown[`b|${DAY}`].f < 0.01, 'the other one goes by its times');
});
test('without a journey too, from the vehicles around', () => {
  const o = own();
  go(o, 88, (t) => void (t % 15 === 0 && known(o)));
  assert(!o.status?.id || o.status.id === `a|${DAY}`, `never another one: ${o.status?.id}`);
  assert(o.status!.isGoing, 'they go in a vehicle, whichever it is');
});
test('a vehicle that the answer has only half of costs none of the others', () => {
  const told: wire.Near[][] = [],
    o = new OwnVehicle(
      () => (name: string, q: { track?: wire.Track }) => {
        if (q.track?.op === 'know') told.push(q.track.near!);
        return rulesNow()(name, q);
      },
      () => ({ engine: 4600, device: 1000 }),
    ),
    whole = hop('a', 1),
    half = { nextSeq: 2, to: undefined, dep: 4720, arr: 4820 };
  o.fix({ ll: ZERO, acc: 6, t: 1_000_000, speed: 0, course: null }, {}, null);
  const ids = (...all: object[]) => {
    told.length = 0;
    o.know(
      all,
      () => 40,
      () => true,
    );
    return told.map((near) => near.map((n) => n.id[0]).join('')).join();
  };
  eq(ids(whole, hop('b', 1)), 'ab');
  eq(ids({ ...hop('b', 1), to: undefined }, whole, { ...hop('c', 1), from: undefined }), 'a');
  eq(ids({ ...hop('b', 1), nextSeq: undefined }, { ...hop('c', 1), dep: NaN }, whole), 'a');
  eq(ids({ ...hop('b', 1), way: undefined, behind: undefined }, whole), 'ba', 'without a way it is still one');
  eq(ids({ ...whole, onward: half }), 'a');
  eq(told[0][0].hop.onward, null, 'where it goes after that is not known then');
});
test('who stays at the stop is in none', () => {
  const o = own();
  o.follow(o.planOf(ride(), 0, trip(), 40));
  for (device = 960; device < 1100; device++) {
    if (device % 15 === 0) known(o);
    o.fix({ ll: east(ZERO, device % 3), acc: 8, t: device * 1000, speed: 0, course: null }, {}, null);
  }
  eq([o.status?.id, o.status?.isGoing, o.show(), o.times()], [null, false, null, null]);
});
test('its place makes the times of the stops ahead', () => {
  const o = own(),
    t = trip();
  o.follow(o.planOf(ride(), 0, t, 40));
  go(o, 80);
  const got = o.times()!;
  eq(got.id, tripKey(t));
  const next = o.corrected(t, got.times, got.isSeen);
  eq(next.calls[1].aimedArr, t.calls[1].arr);
  near(next.calls[1].arr!, 4600 + 95, 25);
  eq([next.liveInfo?.state, next.position], [LiveState.OBSERVED, undefined]);
  eq(t.calls[1].aimedArr, undefined, 'the engine’s own stays as it is');
});

test('off at their stop and away on foot: the vehicle lets them go, and says where that was', () => {
  const o = own();
  o.follow(o.planOf(ride(), 0, trip(), 40));
  // (at the second stop after 100 s, where it stands for 20, and at the last one after another 100)
  let metres = 0;
  const to = (seconds: number, speed: (left: number) => number, end: number, north = 0) => {
    for (let k = 0; k < seconds; k++, device++) {
      const v = Math.min(speed(end - metres), end - metres);
      metres += v;
      const at = east(ZERO, metres);
      o.fix(
        {
          ll: [at[0], at[1] + (north * k) / 111320],
          acc: 6,
          t: device * 1000,
          speed: north || v,
          course: north ? 0 : 90,
        },
        {},
        null,
      );
    }
  };
  const drives = (left: number) => Math.min(10.5, Math.max(1, left / 6));
  device = 960;
  to(40, () => 0, 0);
  to(110, drives, 900);
  to(110, drives, 1800);
  eq([o.status?.id, o.status?.waits?.seq], [`a|${DAY}`, 2], 'it stands at their stop');
  to(60, () => 0, 1800, 1.4);
  eq([o.status?.id, o.status?.gotOff?.id, o.status?.gotOff?.seq, o.show()], [null, `a|${DAY}`, 2, null]);
});

test('off at their stop out of sight of the sky: the steps in what the phone feels tell it', () => {
  const off = (walks: boolean) => {
    const o = own(),
      r = ride();
    r.legs[0].to = r.legs[0].intermediate.pop()!;
    o.follow(o.planOf(r, 0, trip(), 40));
    let metres = 0;
    for (device = 960; device <= 1100; device++) {
      const v = Math.min(900 - metres, Math.min(10, Math.max(0, device - 1000)));
      metres += v;
      o.fix({ ll: east(ZERO, metres), acc: 6, t: device * 1000, speed: v, course: 90 }, {}, null);
    }
    eq([o.status?.id, o.status?.isNearExit], [`a|${DAY}`, true]);
    for (; device <= 1130; device++)
      o.felt(
        Array.from({ length: 50 }, (_, k) => {
          const t = device - 1 + k / 50;
          return { t, x: 0, y: 0, z: -9.81 + (walks ? 3 * Math.sin(4 * Math.PI * t) : 0) };
        }),
      );
    return o.status?.gotOff?.id ?? null;
  };
  eq([off(false), off(true)], [null, `a|${DAY}`]);
});

test('off on foot at a stop before theirs: the followed journey is told so', () => {
  const o = own();
  o.follow(o.planOf(ride(), 0, trip(), 40));
  const step = (id: string, to?: number) => (id === `a|${DAY}` && (to ?? 2) === 2 ? 0 : null);
  eq(o.following(step).watched, true, 'looked for, and not found yet');
  go(o, 50);
  let on = o.following(step);
  eq([on.detected, on.watched, on.carriedOn, on.underWay, on.standing, on.early], [true, false, 0, 0, null, null]);
  // (it halts at the second stop, and they walk away from there)
  let metres = 450;
  for (let k = 0; k < 170; k++) {
    const walks = k >= 90,
      v = walks ? 1.4 : Math.min(900 - metres, 10.5, Math.max(1, (900 - metres) / 6));
    device++;
    if (!walks) metres += v;
    const at = east(ZERO, metres);
    o.fix(
      {
        ll: [at[0], at[1] + (walks ? (1.4 * (k - 90)) / 111320 : 0)],
        acc: 6,
        t: device * 1000,
        speed: v,
        course: walks ? 0 : 90,
      },
      {},
      null,
    );
  }
  on = o.following(step);
  eq([o.status?.id, on.early, on.carriedOn, o.status?.gotOff], [null, 0, null, null]);
  assert(on.earlyAt! > 4_600_000 && on.earlyAt! <= (device + 3600) * 1000, `${on.earlyAt}`);
});

group('On the tracks that were measured');
/** The worker's answer: the tracks lie so many metres to the north of the line. */
const north = (rides: wire.Trip[], metres: number): wire.Hop[] =>
  rides.map(({ hop: h }) => {
    const pts = decodePath(h.way.path, 5).map((p) => [p[0], p[1] + metres / 111320]);
    const survey = {
      ...{ points: encodePath(pts), cum: null, rope: null, tail: null, lead: null, before: null, after: 60 },
      ...{
        side: [0, 1, pts[0][1], pts[0][0], 0],
        passes: false,
        limits: null,
        levels: null,
        tailLevels: null,
        leadLevels: null,
      },
    };
    return { ...h, way: { ...h.way, survey } };
  });
const settled = () => new Promise((done) => setImmediate(done));
await testAsync('they are asked for once they are in it, and then it is measured and drawn on them', async () => {
  const o = own(),
    asked: [boolean, string | null][] = [];
  let there = false;
  o.tracks = (rides: wire.Trip[], linked: boolean, mine: string | null) => (
    asked.push([linked, mine]), there ? Promise.resolve(north(rides, 6)) : null
  );
  o.follow(o.planOf(ride(), 0, trip(), 40));
  eq(asked, [[true, null]], 'a ride of the journey, and they are not in it yet');
  go(o, 40);
  eq(asked.at(-1), [true, `a|${DAY}`], 'that is worth loading them for');
  const lat = () => (o.show()!.at[0] - ZERO[1]) * 111320;
  near(lat(), 0, 0.1);
  there = true;
  o.tracksCame(1);
  await settled();
  near(lat(), 6, 0.1, 'the place in the vehicle');
  const n = asked.length;
  o.fix({ ll: east(ZERO, 360), acc: 6, t: device * 1000, speed: 10, course: 90 }, {}, null);
  eq(asked.length, n, 'not asked for again');
  const v = { ...hop('a', 1), laidPoint: ZERO },
    on = o.show()!,
    { rec } = o.drawn(v, on)!,
    laid = rec.way!.laid!;
  near((laid.pts[0][1] - ZERO[1]) * 111320, 6, 0.1);
  eq([laid.ver, !!laid.shape, laid.beyond!.after, rec.laidPoint], [1, true, 60, null]);
  near(laid.sideFrom![1], laid.pts[0][1], 1e-6);
  eq([laid.sideTo, rec.onward!.way!.laid!.ver], [null, 1]);
  // (the plan is told anew with each answer of the engine: the map knows a line by its points)
  const late = trip();
  late.calls[2] = { ...late.calls[2], arr: late.calls[2].arr! + 60 };
  o.follow(o.planOf(ride(), 0, late, 40));
  await settled();
  assert(o.drawn(v, o.show()!)!.rec.way!.laid === laid, 'the same line');
});
/** It leaves at 1000, brakes into the second stop, stands there from 1100 to 1120 and leaves again: metres and m/s then. */
function drives(t: number): [metres: number, speed: number] {
  const off = (s: number): [number, number] => (s < 10 ? [(s * s) / 2, s] : [10 * s - 50, 10]);
  if (t <= 1000) return [0, 0];
  if (t < 1090) return off(t - 1000);
  if (t < 1100) return [900 - (1100 - t) ** 2 / 2, 1100 - t];
  return t <= 1120 ? [900, 0] : [900 + off(t - 1120)[0], off(t - 1120)[1]];
}
/** Five seconds of pictures from two before `at`, when the tracks come, nine metres beside the line; without `come` they never do. */
async function pictures(at: number, come: boolean, calm: boolean) {
  const o = own(),
    v = hop('a', 1),
    fleet = new VehicleFleet(),
    FPS = 60;
  let there = false;
  o.tracks = (rides: wire.Trip[]) => (there ? Promise.resolve(north(rides, 9)) : null);
  o.follow(o.planOf(ride(), 0, trip(), 40));
  const fix = () => {
    const [metres, speed] = drives(device);
    o.fix({ ll: east(ZERO, metres), acc: 6, t: device * 1000, speed, course: 90 }, {}, null);
  };
  for (device = 960; device < at - 2; device++) fix(), o.show();
  fleet.own = (w: typeof v) => ((on) => on && o.drawn(w, on))(o.show());
  type Seen = { at: number[]; eye: number[]; strength: number; speed: number; change?: number | null };
  const xy = ([lat, lon]: number[]) => [(lon - ZERO[0]) / (east(ZERO, 1)[0] - ZERO[0]), (lat - ZERO[1]) * 111320],
    seen: Seen[] = [];
  for (let k = 0; k < 5 * FPS; k++) {
    device = at - 2 + k / FPS;
    if (k % FPS === 0) fix();
    if (come && k === 2 * FPS + 7) {
      there = true;
      o.tracksCame(1);
      await settled();
    }
    fleet.frame([v], device + 3600, device, { zoom: 16, calm });
    const s = fleet.shown()[`a|${DAY}`] as unknown as Seen;
    seen.push({ ...s, at: xy(s.at), eye: xy(s.eye) });
  }
  return seen;
}
for (const [when, at] of [
  ['drives', 1050],
  ['brakes', 1095],
  ['stands', 1110],
  ['starts', 1125],
] as const)
  await testAsync(`tracks that come late, while it ${when}: no leap, and no other speed`, async () => {
    for (const calm of [false, true]) {
      const [seen, without] = [await pictures(at, true, calm), await pictures(at, false, calm)],
        steps = seen.slice(1).map((s, k) => ({ s, was: seen[k] })),
        most = (of: (x: (typeof steps)[0]) => number) => Math.max(...steps.map(of)),
        off = (k: 0 | 1) => (x: (typeof steps)[0]) => Math.abs(x.s.at[k] - x.was.at[k]),
        aside = most((x) => off(1)(x) * x.s.strength),
        camera = most(({ s, was }) => Math.hypot(s.eye[0] - was.eye[0], s.eye[1] - was.eye[1])),
        fading = seen.filter((s) => s.change != null).length / 60,
        [along, speed] = [
          Math.max(...seen.map((s, k) => Math.abs(s.at[0] - without[k].at[0]))),
          Math.max(...seen.map((s, k) => Math.abs(s.speed - without[k].speed))),
        ];
      console.log(
        `  ${when}${calm ? ', reduced motion' : ''}: a picture moves it ${aside.toFixed(2)} m aside as far as it is seen, and the camera ${camera.toFixed(2)} m; it fades for ${fading.toFixed(2)} s; ${along.toFixed(2)} m and ${speed.toFixed(2)} m/s from where it is without them; ${seen.at(-1)!.at[1].toFixed(1)} m aside at the end`,
      );
      near(seen[0].at[1], 0, 0.1, 'on the line at first');
      assert(along < 0.5 && speed < 0.3, 'as far along and as fast as without them');
      if (calm) {
        eq(fading, 0, 'nothing fades');
        assert(
          steps.every((x) => off(1)(x) <= 0.04 * off(0)(x) + 0.01),
          'aside only as it drives',
        );
        assert(
          seen.every((s) => s.at.join() === s.eye.join()),
          'no camera glides',
        );
        if (when === 'stands') near(seen.at(-1)!.at[1], 0, 0.1, 'it stands where it stood');
      } else {
        near(seen.at(-1)!.at[1], 9, 0.1, 'on its track at the end');
        // (at ten metres a second it goes 0.17 m from one picture to the next)
        assert(aside < 0.6 && camera < 1.2, 'nothing leaps');
        near(fading, 0.6, 0.05);
      }
    }
  });
await testAsync('an answer that comes too late counts no more, and without one it is as it was sent', async () => {
  const told: { op: string; ids: string[]; laid: boolean }[] = [],
    waits: ((hops: wire.Hop[] | null) => void)[] = [],
    o = new OwnVehicle(
      () => (name: string, q: { track?: wire.Track }) => {
        const { op, plan, near } = q.track ?? {};
        if (op === 'plan') told.push({ op, ids: [plan?.id ?? ''], laid: !!plan?.hops[0].way.survey });
        if (op === 'know') told.push({ op, ids: near!.map((v) => v.id), laid: !!near![0]?.hop.way.survey });
        return rulesNow()(name, q);
      },
      () => ({ engine: 4600, device: 1000 }),
    );
  let rides: wire.Trip[] = [];
  o.tracks = (asked: wire.Trip[]) => ((rides = asked), new Promise((done) => waits.push(done)));
  const one = o.planOf(ride(), 0, trip(), 40);
  o.follow(one);
  o.follow(one);
  eq([told.length, waits.length], [0, 1], 'asked once');
  o.follow(null);
  waits[0](north(rides, 6));
  await settled();
  eq(told, [{ op: 'plan', ids: [''], laid: false }], 'no journey is followed any more');
  o.follow(one);
  waits[1](null);
  await settled();
  eq(told.at(-1), { op: 'plan', ids: [`a|${DAY}`], laid: false });
  o.fix({ ll: ZERO, acc: 6, t: 1_000_000, speed: 0, course: null }, {}, null);
  known(o);
  waits[2](north(rides, 6));
  await settled();
  eq([told.at(-1)!.op, told.at(-1)!.laid], ['know', true]);
  const n = told.length;
  known(o);
  o.reset();
  waits[3](north(rides, 6));
  await settled();
  eq(told.length, n, 'where they were counts no more, nor what was round it');
});

group('Without it all is as before');
test('no rules yet, no fix, or a question nobody can read: nothing is known, and nothing is thrown', () => {
  const none = new OwnVehicle(
    () => undefined,
    () => ({ engine: 0, device: 0 }),
  );
  none.fix({ ll: ZERO, acc: 5, t: 0 }, {}, null);
  none.follow(null);
  eq([none.status, none.show(), none.times()], [null, null, null]);
  const o = own();
  known(o);
  eq(o.status, null);
  o.fix({ ll: [NaN, NaN], acc: NaN, t: 0 }, {}, null);
  eq(o.show(), null);
  // (a question that the rules cannot read is no fault of the page's)
  const deaf = new OwnVehicle(
    () => () => {
      throw new Error('cannot be read');
    },
    () => ({ engine: 0, device: 0 }),
  );
  deaf.fix({ ll: ZERO, acc: 5, t: 0 }, {}, null);
  known(deaf);
  const t = trip();
  eq([deaf.planOf(ride(), 0, t, 40), deaf.select([], { off: -1, from: 0, now: 0 })], [null, null]);
  assert(deaf.corrected(t, [{ seq: 1, arr: 1, dep: null }], true) === t);
});
test('no times of its place: the trip stays the one it is', () => {
  const o = own(),
    t = trip();
  assert(o.corrected(t, [], true) === t);
  eq(o.isNews(t, [{ seq: 1, arr: t.calls[1].arr! + 10, dep: null }]), false, 'ten seconds are no news');
  eq(o.isNews(t, [{ seq: 1, arr: t.calls[1].arr! + 20, dep: null }]), true);
});
finish('own vehicle');
