// The journeys you saved, as cards of the page Now (docs/look-13.md): which are shown and where, what one says, when its live times are asked for, and what
// "Remove" and "Undo" do. The cases are those of the iPhone app's SavedCardTests.
//   node apps/web/tests/test_look_now_saved.mts
import fs from 'node:fs';
import path from 'node:path';
import { SAVED_JOURNEYS, type SavedJourney } from '../src/saved-places.ts';
import {
  MOST,
  goesTo,
  isDue,
  isOld,
  placed,
  restOf,
  ridesIn,
  saysOf,
  whenOf,
  writtenOf,
  type SavedCard,
  type SavedRide,
} from '../src/shell/now-saved-rules.ts';
import type { RideAsk } from '../src/shell/now-saved-rules.ts';
import { useBackend } from '../src/store.ts';
import {
  ROOT,
  SRC_URL,
  assert,
  deepEq,
  eq,
  finish,
  group,
  memStorage,
  test,
  testAsync,
  withMocks,
} from './test-util.mts';

const T = Date.parse('2026-12-27T14:05:00+01:00') / 1000,
  MIN = 60,
  H = 3600;
const end = (title: string, lng: number) => ({ title, lngLat: [lng, 47] as LngLat, kanteId: `st:${title}` });
/** Bern 14:05 – Olten 14:32, 14:40 – Zürich HB 15:10. */
const saved = (
  id = 'a',
  dep = T,
  description = '14:05 – 15:10 · IC 8 → 107\n14:05 Bern → 14:32 Olten · IC 8\n14:40 Olten → 15:10 Zürich HB · 107',
): SavedJourney =>
  ({
    id,
    dep,
    arr: dep + 65 * MIN,
    t: 1,
    j: {
      from: end('Bern', 7.4),
      to: end('Zürich HB', 8.5),
      mode: 'dep',
      at: dep,
      rides: 'x|1:20|20261227|3|5 y|20261227|1|9',
      description,
    },
  }) as SavedJourney;
const ride = (from: string, to: string, dep: number, arr: number, more: Partial<SavedRide> = {}): SavedRide => ({
  label: 'IC 8',
  from,
  to,
  dep: T + dep * MIN,
  arr: T + arr * MIN,
  late: 0,
  ...more,
});
const both = (a: Partial<SavedRide> = {}, b: Partial<SavedRide> = {}) => ({
  at: T,
  rides: [ride('Bern', 'Olten', 0, 27, a), ride('Olten', 'Zürich HB', 35, 65, b)],
});

group('What was written down with it');
test('its rides, for the questions to the engine; none of one from a short link', () => {
  deepEq(ridesIn(saved().j.rides), [
    { id: 'x|1:20', date: '20261227', from: 3, to: 5 },
    { id: 'y', date: '20261227', from: 1, to: 9 },
  ]);
  deepEq([ridesIn('1k2j3h'), ridesIn('')], [[], []]);
});
test('lines, stops and times without any answer, and the walks at both ends', () => {
  const w = writtenOf(saved());
  deepEq(w, {
    rides: [ride('Bern', 'Olten', 0, 27), { ...ride('Olten', 'Zürich HB', 35, 65), label: '107' }],
    before: 0,
    after: 0,
  });
  const walked = writtenOf(saved('a', T - 10 * MIN, '13:55 – 15:16 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8'));
  deepEq([walked.before, walked.after, walked.rides[0].dep], [600, 360, T]);
  const night = writtenOf(saved('a', T, '23:50 – 00:20 · S1\n23:58 Bern → 00:20 Thun · S1'));
  deepEq([night.before, night.after, night.rides[0].arr - night.rides[0].dep], [480, 0, 22 * MIN]);
  eq(
    writtenOf(saved('a', T, '14:04 – 15:10 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8')).before,
    0,
    'a minute is no walk',
  );
  deepEq(writtenOf(saved('a', T, 'whatever it was')), { rides: [], before: 0, after: 0 });
});

group('What a card says');
const says = (now: number, heard = null as ReturnType<typeof both> | null, s = saved()) => saysOf(s, heard, now);
test('when it leaves: in minutes when it is near, else the time and the day', () => {
  const when = (min: number, s = saved()) => {
    const now = T - min * MIN;
    return whenOf(says(now, null, s), now);
  };
  deepEq(when(12), { word: 'Leaves in', min: 12 });
  deepEq(when(0), { word: 'Leaves in', min: 0 });
  deepEq(when(120), { word: 'Leaves at', at: T, day: null });
  deepEq(when(24 * 60), { word: 'Leaves at', at: T, day: 'tomorrow' });
  const walk = saved('a', T - 10 * MIN, '13:55 – 15:10 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8');
  deepEq(when(22, walk), { word: 'Leave in', min: 12 }, 'it begins on foot: it is you who leaves');
  deepEq(
    [when(-1), when(-66)],
    [
      { word: 'Left at', at: T },
      { word: 'Arrived', at: T + 65 * MIN },
    ],
  );
});
test('late: it leaves and arrives later, and the walk goes with it', () => {
  const v = says(T, both({ dep: T + 4 * MIN, late: 4 }, { arr: T + 70 * MIN }));
  deepEq([v.is, v.leave, v.arrive, whenOf(v, T)], ['ahead', T + 4 * MIN, T + 70 * MIN, { word: 'Leaves in', min: 4 }]);
  const walk = saved('a', T - 10 * MIN, '13:55 – 15:16 · IC 8\n14:05 Bern → 15:10 Zürich HB · IC 8'),
    w = saysOf(walk, { at: T, rides: [ride('Bern', 'Zürich HB', 5, 70)] }, T - H);
  deepEq([w.leave, w.arrive], [T - 5 * MIN, T + 76 * MIN]);
});
test('cancelled, a stop left out, a change that is missed: said, and not counted down to', () => {
  const off = (h: ReturnType<typeof both>, now = T - 12 * MIN) => {
    const v = says(now, h);
    return [v.off?.why ?? null, v.off?.ride.from ?? null, whenOf(v, now).word];
  };
  deepEq(off(both()), [null, null, 'Leaves in']);
  deepEq(off(both({ off: 'cancelled' })), ['cancelled', 'Bern', 'Leaves at']);
  deepEq(off(both({}, { off: 'to' })), ['to', 'Olten', 'Leaves at']);
  deepEq(off(both({ arr: T + 36 * MIN, late: 9 })), ['missed', 'Olten', 'Leaves at']);
  deepEq(off(both({ arr: T + 35 * MIN })), [null, null, 'Leaves in'], 'to the minute it is still one');
  deepEq(off(both({ off: 'cancelled' }), T + 10 * MIN)[0], null, 'it has left by now, whatever is said of it');
  deepEq(off(both({ off: 'to' }), T + 10 * MIN)[0], 'to', 'on the way there it matters where it stops');
});
test('a line keeps the name it was saved with: the vehicle\'s trip may only say "S"', () => {
  deepEq(
    says(T, both({ label: 'IC' }, { label: '' })).rides.map((r) => r.label),
    ['IC 8', '107'],
  );
});
test('a ride the engine does not know is told as it was saved', () => {
  const v = says(T - H, { at: T, rides: [null, ride('Olten', 'Zürich HB', 35, 68)] } as unknown as ReturnType<
    typeof both
  >);
  deepEq([v.leave, v.arrive, v.rides[0].label], [T, T + 68 * MIN, 'IC 8']);
});

group('Which are shown, and where');
const card = (id: string, inH: number, pinned = false, now = T): SavedCard => {
  const s = saved(id, now + inH * H);
  return { s, says: saysOf(s, null, now), pinned };
};
const at = (cards: SavedCard[], all = false) => {
  const p = placed(cards, T, all);
  return [p.above.map((c) => c.s.id).join(''), p.below.map((c) => c.s.id).join(''), p.more];
};
test('what leaves within three hours or is under way stands above Home and Work, the others below', () => {
  deepEq(at([card('a', -0.5), card('b', 2), card('c', 5)]), ['ab', 'c', 0]);
  deepEq(at([card('b', 20), card('c', 50)]), ['', 'bc', 0]);
});
test('three at most, the rest on demand; the pinned come first and are never left out', () => {
  eq(MOST, 3);
  const five = [card('a', 1), card('b', 5), card('c', 6), card('d', 7), card('e', 8)];
  deepEq(
    [at(five), at(five, true)],
    [
      ['a', 'bc', 2],
      ['a', 'bcde', 0],
    ],
  );
  deepEq(at([card('a', 1), card('b', 5), card('c', 60, true), card('d', 70)]), ['ca', 'b', 1]);
  deepEq(at([1, 2, 3, 4].map((i) => card(`${i}`, 20 * i, true))), ['1234', '', 0]);
});
test('one that has arrived comes last, not before what is still ahead', () =>
  deepEq(at([card('a', -1.5), card('b', 1), card('c', 9)]), ['b', 'ca', 0]));
test('where it goes, whatever the place is called there', () => {
  deepEq(
    [goesTo(saved(), [8.5, 47]), goesTo(saved(), [8.6, 47], 'st:Zürich HB'), goesTo(saved(), [8.6, 47], 'st:Bern')],
    [true, true, false],
  );
});

group('Asked seldom');
test('often in the last hour and on the way, seldom before, once long before, never once it is there', () => {
  deepEq(
    [0.5, 3, 20, 100].map((h) => restOf(says(T - h * H), T - h * H)),
    [90, 600, 3600, Infinity],
  );
  deepEq([restOf(says(T + 600), T + 600), restOf(says(T + 2 * H), T + 2 * H)], [90, Infinity]);
  const due = (now: number, asked: number | null, tried = asked) => isDue(says(now), { asked, tried }, now);
  deepEq(
    [
      due(T - H, null),
      due(T - 600, T - 640),
      due(T - 600, T - 700),
      due(T - 3 * H, T - 3 * H - 100),
      due(T - 90 * H, T - 100 * H),
      due(T + 2 * H, null),
    ],
    [true, false, true, false, false, false],
  );
  eq(isDue(says(T - H), { asked: null, tried: T - H - 5 }, T - H), false, 'not twice within 20 s');
  deepEq(
    [
      isOld(says(T - 600), T - 700, T - 600),
      isOld(says(T - 600), T - 800, T - 600),
      isOld(says(T - 9 * H), T - 12 * H, T - 9 * H),
    ],
    [false, true, false],
  );
});
await testAsync("a vehicle's trip as a ride: its times, platform, delay and what is off", async () => {
  await withMocks(
    [
      ['engine-journey.ts', { runs: () => true }, SRC_URL],
      ['ride-trouble.ts', { rideTrouble: () => null }],
      [
        'journey-steps.ts',
        {
          buildSteps: () => [],
          endOf: () => 0,
          isRide: () => true,
          spareOf: () => ({}),
          startOf: () => 0,
          lineLabel: (l: { name: string }) => l.name,
          liveMs: (c: Record<string, number> | undefined, w: string) => (c?.[w] == null ? null : c[w] * 1000),
          stopName: (c: { quay: { stationName: string } }) => c.quay.stationName,
          lateMin: (c: { dep: number; aimedDep: number }) => Math.round((c.dep - c.aimedDep) / 60),
        },
      ],
    ],
    async () => {
      const { rideOf } = (await import(`${new URL('../src/shell/now-option.ts', import.meta.url).href}`)) as {
        rideOf(t: unknown, a: RideAsk): SavedRide | null;
      };
      const call = (seq: number, stationName: string, more = {}) => ({
          seq,
          quay: { stationName, label: '7' },
          dep: 700,
          aimedDep: 520,
          arr: 690,
          ...more,
        }),
        ask = { id: 'x', date: '', from: 2, to: 3 };
      const trip = {
        cancelled: false,
        line: { name: 'IC 8', category: 'IC' },
        calls: [call(1, 'Thun'), call(2, 'Bern', { plannedLabel: '4' }), call(3, 'Olten', { arr: 900 })],
      };
      deepEq(rideOf(trip, ask), {
        label: 'IC 8',
        from: 'Bern',
        to: 'Olten',
        dep: 700,
        arr: 900,
        late: 3,
        category: 'IC',
        quay: '7',
        planned: '4',
      });
      eq(rideOf({ ...trip, cancelled: true }, ask)?.off, 'cancelled');
      eq(rideOf({ ...trip, calls: [trip.calls[1], { ...trip.calls[2], skipped: true }] }, ask)?.off, 'to');
      eq(rideOf(trip, { ...ask, to: 9 }), null, 'a stop it does not make at all');
    },
  );
});

group('Removed, and back');
test('"Undo" brings the very journey back, and not twice', () => {
  useBackend(memStorage());
  try {
    const now = (T - H) * 1000,
      [a, b] = [saved('a'), { ...saved('b', T + H), j: { ...saved().j, rides: 'z|20261227|1|2' } }];
    SAVED_JOURNEYS.KEY.set([a, b]);
    const ids = () =>
      SAVED_JOURNEYS.list(now)
        .map((s) => s.id)
        .join('');
    eq(ids(), 'ab');
    SAVED_JOURNEYS.remove('a', now);
    eq(ids(), 'b');
    deepEq([SAVED_JOURNEYS.restore(a, now), ids(), SAVED_JOURNEYS.restore(a, now), ids()], [true, 'ab', true, 'ab']);
    eq(
      SAVED_JOURNEYS.restore({ ...a, id: 'old', arr: T - 9 * H, j: { ...a.j, rides: 'o|20261227|1|2' } }, now),
      false,
      'one that is over by now',
    );
  } finally {
    useBackend(null);
  }
});
test('its words are in all three languages', () => {
  const words = [
    'Leaves in',
    'Leaves at',
    'Leave in',
    'Leave at',
    'Left at',
    'Arrived',
    'Leaves',
    'Set off',
    'Saved journeys',
    'Show all',
    'Show fewer',
    'is cancelled',
    'no longer stops at',
    'Not enough time to change at',
    'Could not change your saved journeys on this device.',
  ];
  for (const l of ['de', 'fr', 'it']) {
    const all = JSON.parse(fs.readFileSync(path.join(ROOT, `shared/i18n/${l}.json`), 'utf8')) as Record<string, string>;
    assert(
      words.every((w) => all[w]),
      `${l}: ${words.filter((w) => !all[w]).join(', ')}`,
    );
  }
});
finish('look_now_saved');
