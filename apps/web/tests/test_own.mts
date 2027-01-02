// The vehicle the traveller sits in (src/own.ts, with the rules from Rust), on a made-up tram: found, given to the map where the phone has it, and measured on the tracks that the map knows.
//   node --experimental-test-module-mocks apps/web/tests/test_own.mts
import { LiveState, Mode, decodePath, encodePath, type StopCall, type Trip } from '../src/kante-api.ts';
import type * as wire from '../src/own-wire.ts';
import {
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
  withRules,
  east,
} from './test-util.mts';

const { OwnVehicle, tripKey } = await loadMod('own.ts', SRC_URL);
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
const bare = { motion: null, run: null, survey: null };
/** One that goes from stop `k - 1` to the next, so many metres to the north, as the map tells of it. */
const near1 = (id: string, k: number, north = 0): wire.Near => {
  const [from, to] = [STOPS[k - 1], STOPS[k]].map((p): LngLat => [p[0], p[1] + north / 111320]),
    hop = {
      ...{ from: [from[1], from[0]], to: [to[1], to[0]], dep: 4600 + 120 * (k - 1), arr: 4580 + 120 * k, seq: k },
      ...{ way: { ...bare, path: encodePath([from, to], 5), start: 0, end: 1 }, behind: null, onward: null },
      ...{ mode: 'tram' as const, name: '9', marks: { from: null, to: null, onward: null }, onRequest: false },
    };
  return { id: `${id}|${DAY}`, length: 40, isLive: true, likely: null, hop };
};

/** A map, and what it was told. */
function aMap() {
  const told = { carried: [] as string[], laid: [] as (wire.Plan | null)[], near: [] as (LngLat | null)[] };
  return {
    told,
    plan: undefined as string | undefined,
    takes: true,
    near(at: LngLat | null) {
      told.near.push(at);
      return JSON.stringify([near1('a', 1), near1('b', 1, 33)]);
    },
    shown: () => undefined,
    lay: (plan: wire.Plan | null) => void told.laid.push(plan),
    dot: () => null,
    carry(text: string) {
      told.carried.push(text);
      return this.takes;
    },
    length: () => 40,
  };
}
let device = 900;
const own = (map = aMap()) => {
  device = 900;
  const { told } = map;
  const host = { ...map, plan: () => map.plan, carry: (text: string) => (told.carried.push(text), map.takes) };
  return new OwnVehicle(rulesNow, () => ({ engine: device + 3600, device }), host);
};
type Own = ReturnType<typeof own>;
/** They stand at the first stop, and go off at 1000: ten m/s after ten seconds. `seconds` of it. */
function go(o: Own, seconds: number, each = (_t: number, _metres: number) => {}) {
  let metres = 0;
  for (device = 960; device < 1000 + seconds; device++) {
    const speed = Math.min(10, Math.max(0, device - 1000));
    metres += speed;
    o.fix({ ll: east(ZERO, metres), acc: 6, t: device * 1000, speed, course: 90 });
    each(device, metres);
  }
  device--;
  return metres;
}
type Ridden = { id: string; share: number; hop?: wire.Hop; dot?: number[] } | null;
const last = (map: ReturnType<typeof aMap>) => (JSON.parse(map.told.carried.at(-1)!) as { own: Ridden }).own;

group('The vehicle they sit in');
test('on the ride of their journey: seconds after it leaves, and given to the map where the phone is', () => {
  const map = aMap(),
    o = own(map);
  o.follow(o.planOf(ride(), 0, trip()));
  eq(
    map.told.laid.at(-1)?.hops[0].name,
    '9',
    'the map lays it on its tracks, and finds where a tram of that line halts',
  );
  let since: number | null = null;
  const metres = go(o, 50, (t) => {
    o.draw();
    if (t === 960) o.know();
    if (o.status?.id) since ??= t;
  });
  eq([o.status?.id, o.status?.isUnderWay], [`a|${DAY}`, true]);
  assert(since! < 1012, `known at ${since}`);
  const on = last(map)!;
  eq(on.id, `a|${DAY}`);
  near(on.share * 900, metres, 25, 'the middle of the tram');
  eq(on.hop ?? null, null, 'its way is told once');
  // The map was lost, and does not know it: all of it is said again.
  map.takes = false;
  o.draw();
  map.takes = true;
  o.draw();
  eq(last(map)?.hop?.seq, 1);
  // Nobody is anywhere any more: that is said once.
  o.reset();
  o.draw();
  const said = map.told.carried.length;
  o.draw();
  eq([last(map), map.told.carried.length], [null, said]);
});
test('without a journey too, from the vehicles around', () => {
  const map = aMap(),
    o = own(map);
  o.know();
  eq(map.told.near, [], 'nobody knows where they are');
  go(o, 88, (t) => void (t % 15 === 0 && o.know()));
  assert(map.told.near.length > 3 && map.told.near[0], 'those round them');
  assert(!o.status?.id || o.status.id === `a|${DAY}`, `never another one: ${o.status?.id}`);
  assert(o.status!.isGoing, 'they go in a vehicle, whichever it is');
});
test('it is measured on the tracks once the map has them', () => {
  const map = aMap(),
    o = own(map),
    plan = o.planOf(ride(), 0, trip());
  o.follow(plan);
  go(o, 40);
  o.draw();
  const lat = () => (o.status!.at![0] - ZERO[1]) * 111320;
  near(lat(), 0, 0.1);
  const hops = plan!.hops.map((h: wire.Hop) => {
    const points = decodePath(h.way.path, 5).map((p): LngLat => [p[0], p[1] + 6 / 111320]),
      ends = { tail: null, lead: null, before: null, after: 60, tailLevels: null, leadLevels: null },
      side = [0, 1, points[0][1], points[0][0], 0],
      line = { points: encodePath(points), cum: null, rope: null, side, passes: false, limits: null, levels: null };
    return { ...h, way: { ...h.way, survey: { ...ends, ...line } } };
  });
  map.plan = JSON.stringify({ id: 'another', hops });
  o.know();
  o.draw();
  near(lat(), 0, 0.1, 'of a ride that is not followed any more');
  map.plan = JSON.stringify({ id: `a|${DAY}`, hops });
  o.know();
  o.draw();
  near(lat(), 6, 0.1, 'the place in the vehicle');
  assert(last(map)?.hop?.way.survey, 'and so the map draws it');
  const laid = map.told.laid.length;
  o.follow(plan);
  eq(map.told.laid.length, laid, 'not asked for again');
  o.follow(null);
  eq(map.told.laid.at(-1), null);
});

group('Without it all is as before');
test('no rules yet, no fix, or a question nobody can read: nothing is known, and nothing is thrown', () => {
  const none = new OwnVehicle(
    () => undefined,
    () => ({ engine: 0, device: 0 }),
    aMap(),
  );
  none.fix({ ll: ZERO, acc: 5, t: 0 });
  none.follow(null);
  none.draw();
  eq(none.status, null);
  const map = aMap(),
    o = own(map);
  o.fix({ ll: [NaN, NaN], acc: NaN, t: 0 });
  o.know();
  o.draw();
  eq(map.told.carried, []);
  // (a question that the rules cannot read is no fault of the page's)
  const deaf = new OwnVehicle(
    () => () => {
      throw new Error('cannot be read');
    },
    () => ({ engine: 0, device: 0 }),
    map,
  );
  deaf.fix({ ll: ZERO, acc: 5, t: 0 });
  deaf.know();
  eq([deaf.planOf(ride(), 0, trip()), deaf.select([], { off: -1, from: 0, now: 0 })], [null, null]);
});
finish('own vehicle');
