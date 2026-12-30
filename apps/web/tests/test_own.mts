// The vehicle the traveller sits in (src/own.ts, with the rules from Rust), on a made-up tram: found, drawn where the phone is, its times, and off it again.
//   node --experimental-test-module-mocks apps/web/tests/test_own.mts
import { LiveState, Mode, encodePath, type StopCall, type Trip } from '../src/kante-api.ts';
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
  way,
  withRules,
  east,
} from './test-util.mts';

const { OwnVehicle, tripKey } = await loadMod('own.ts', SRC_URL);
const { VehicleLayout } = await loadMod('live.ts', SRC_URL);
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
    drawn = o.drawn(v, on, 5)!;
  near((drawn.ll[0] - ZERO[0]) / (east(ZERO, 1)[0] - ZERO[0]), metres, 25, 'the middle of the tram');
  eq(drawn.rec.nextSeq, 1);
  eq(o.drawn(hop('b', 1), on, 5), null, 'not another one');
  // (the map takes it as it is, whatever its times say, and holds it back for nobody)
  const layout = new VehicleLayout();
  layout.own = (v: ReturnType<typeof hop>, ms: number) => o.drawn(v, on, ms);
  layout.step([v, hop('b', 1)], 4600, 5);
  eq(layout.shown.get(`a|${DAY}`).ll, drawn.ll);
  assert(layout.shown.get(`b|${DAY}`).f < 0.01, 'the other one goes by its times');
});
test('without a journey too, from the vehicles around', () => {
  const o = own();
  go(o, 88, (t) => void (t % 15 === 0 && known(o)));
  assert(!o.status?.id || o.status.id === `a|${DAY}`, `never another one: ${o.status?.id}`);
  assert(o.status!.isGoing, 'they go in a vehicle, whichever it is');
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
});
test('no times of its place: the trip stays the one it is', () => {
  const o = own(),
    t = trip();
  assert(o.corrected(t, [], true) === t);
  eq(o.isNews(t, [{ seq: 1, arr: t.calls[1].arr! + 10, dep: null }]), false, 'ten seconds are no news');
  eq(o.isNews(t, [{ seq: 1, arr: t.calls[1].arr! + 20, dep: null }]), true);
});
finish('own vehicle');
