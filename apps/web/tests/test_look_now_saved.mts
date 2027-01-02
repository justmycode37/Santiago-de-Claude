// The journeys you saved, as cards of the page Now (docs/look-13.md): which are shown and where, what one says, when its live times are asked for, and what
// "Remove" and "Undo" do. The cases are those of the iPhone app's SavedCardTests.
//   node --experimental-test-module-mocks apps/web/tests/test_look_now_saved.mts
import { resolveSettings } from '../src/settings-store.ts';
import { create } from '@bufbuild/protobuf';
import * as PB from '../src/gen/kante/v1/engine_pb.js';
import { rejects } from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { SAVED_JOURNEYS, type SavedJourney } from '../src/saved-places.ts';
import { questions } from '../src/shell/now-rules.ts';
import {
  MOST,
  goesTo,
  isDue,
  isOld,
  placed,
  restOf,
  whenOf,
  type SavedCard,
  type SavedSays,
} from '../src/shell/saved-card.ts';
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
  loadMod,
  defer,
  hearer,
  refreshAsked,
  refreshed,
  test,
  testAsync,
  withMocks,
  withRules,
} from './test-util.mts';

withRules();
await (await import('../src/rules.ts')).loadRules();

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
      rides: 'st:a|1|st:b|IC8 st:b|2|st:c|107',
      description,
    },
  }) as SavedJourney;
// The old card compared trip times without the walk between platforms.
const asked: PB.HeldJourney[][] = [],
  plans: PB.PlanRequest[] = [];
let refresh = async () => create(PB.RefreshResponseSchema, { realtime: true }),
  planned = create(PB.PlanResponseSchema),
  unavailable = false;
const engine = {
  failure: () => 'offline',
  async refresh(question: string) {
    asked.push(refreshAsked(question).journeys);
    return refreshed(await refresh());
  },
  async plan(body: PB.PlanRequest) {
    if (unavailable) throw new Error('offline');
    plans.push(body);
    return planned;
  },
};
let savedTimes: (s: SavedJourney) => {
    saved: SavedJourney;
    available: boolean;
    opened: Promise<void> | null;
    heard: number | null;
    asked: number | null;
    tried: number | null;
    says(now: number): SavedSays;
    refresh(now: number, current: () => boolean): Promise<void>;
  },
  snapshot: (j: PB.Journey, station?: boolean, live?: PB.RefreshResponse) => string;
await withMocks(
  [
    ['engine.ts', { KANTE: engine }, SRC_URL],
    [
      'settings.ts',
      { SETTINGS: { prefs: () => ({ walkKmh: 4.7 }), routing: () => resolveSettings({ walkKmh: 4.7 }).options } },
      SRC_URL,
    ],
  ],
  async () => {
    ({ savedTimes } = await loadMod('shell/saved-times.ts', SRC_URL));
    const { journeyOf } = await loadMod('engine-journey.ts', SRC_URL),
      hears = await hearer(),
      { snapshotOf } = await loadMod('saved-snapshot.ts', SRC_URL);
    snapshot = (j, station = false, live) => {
      const conn = journeyOf(j);
      if (live) hears(conn, { ...live, said: live.said[0] }, (T - 900) * 1000);
      return snapshotOf(conn, station);
    };
  },
);
const whenSaved = (s: SavedJourney, now: number) => savedTimes(s).says(now);
const says = (now: number) => whenSaved(saved(), now);
const date = '2026-12-27';
const trip = (id = 'original') =>
  create(PB.JourneySchema, {
    id,
    dep: T - 300,
    arr: T + 3900,
    legs: [
      { kind: { case: 'walk', value: { kind: PB.WalkKind.ACCESS, dep: T - 300, durationS: 300, distanceM: 450 } } },
      {
        kind: {
          case: 'ride',
          value: {
            tripId: id,
            serviceDate: date,
            line: { category: 'IC', name: 'IC 8' },
            from: { seq: 1, dep: T, quay: { stationName: 'Bern', label: '4', pos: { latE7: 469123456 } } },
            to: { seq: 2, arr: T + 1500, quay: { stationName: 'Olten' } },
          },
        },
      },
      { kind: { case: 'walk', value: { kind: PB.WalkKind.TRANSFER, dep: T + 1500, durationS: 420, distanceM: 510 } } },
      {
        kind: {
          case: 'ride',
          value: {
            tripId: 'second',
            serviceDate: date,
            line: { category: 'S', name: 'S 2' },
            from: { seq: 3, dep: T + 1800, quay: { stationName: 'Olten' } },
            to: { seq: 4, arr: T + 3900, quay: { stationName: 'Zürich HB' } },
          },
        },
      },
    ],
    said: {
      leave: T - 300,
      beThere: T,
      arrive: T + 3900,
      rides: [
        { firstLeg: 1, lastLeg: 1 },
        { firstLeg: 3, lastLeg: 3 },
      ],
    },
  });
const live = (lateMin: number) =>
  create(PB.RefreshResponseSchema, {
    realtime: true,
    trips: [
      {
        tripId: 'original',
        serviceDate: date,
        calls: [
          { seq: 1, dep: T + lateMin * 60, quay: { stationName: 'Bern', label: '7' } },
          { seq: 2, arr: T + 1560, quay: { stationName: 'Olten' } },
        ],
      },
    ],
    said: [
      {
        leave: T - 300 + lateMin * 60,
        beThere: T + lateMin * 60,
        arrive: T + 3950,
        lateMin,
        rides: [
          { firstLeg: 1, lastLeg: 1, board: { movedFrom: '4' } },
          { firstLeg: 3, lastLeg: 3 },
        ],
        changes: [{ level: PB.ChangeLevel.MISSED }],
      },
    ],
  });
const current = () => true;
group('Saved journey and its live answer');
await testAsync('what the version before kept opens, once the page has what it reads a journey with', async () => {
  // (written at 67d4b4b97 by the test that has `live(4)` of the first train)
  const old = JSON.parse(fs.readFileSync(new URL('saved-by-earlier.json', import.meta.url), 'utf8')),
    card = savedTimes({ ...saved(), snapshot: JSON.stringify(old) }),
    by = old.dep + 300 - T,
    at = T + by - 600;
  assert(!!card.opened && !card.available, 'it is not read yet');
  deepEq([card.says(at).rides, card.says(at).leave], [[], saved().dep], 'as it was written down');
  await card.opened;
  const says = card.says(at);
  deepEq([card.available, card.heard, card.asked], [true, null, old.legs[1].kind.value.known.at / 1000]);
  deepEq(
    [says.leave, says.arrive, says.off?.why, says.rides[0].late, says.rides[0].quay, says.rides[0].planned],
    [T + by - 60, T + by + 3950, 'missed', 4, '7', '4'],
  );
  refresh = async () => create(PB.RefreshResponseSchema, { realtime: true });
  await rejects(card.refresh(at, current));
  const leg = asked.at(-1)![0].legs[1].kind;
  assert(leg.case === 'ride' && leg.value.dep === T + by && leg.value.lastDep === T + by + 240);
  const doors = asked.at(-1)![0].legs.flatMap(({ kind }) => (kind.case === 'walk' ? [kind.value.door] : []));
  deepEq(doors, [false, true]);
  asked.length = 0;
});
await testAsync(
  'a positive gap can still miss the connection. One local refresh sends the walk and displays what Rust said',
  async () => {
    useBackend(memStorage());
    try {
      const s = saved('a', T - 300, 'Written fallback without times'),
        now = (T - H) * 1000;
      assert(SAVED_JOURNEYS.add(s.j, s.dep, s.arr, now, snapshot(trip())));
      const stored = SAVED_JOURNEYS.list(now)[0];
      assert(
        stored.snapshot && !stored.snapshot.includes('469123456') && !JSON.stringify(stored.j).includes('original'),
      );
      const card = savedTimes(stored);
      refresh = async () => live(4);
      await card.refresh(T - 600, current);
      const a = card.says(T - 600);
      deepEq(
        [asked.length, asked[0].length, asked[0][0].legs.map((l) => l.kind.case)],
        [1, 1, ['walk', 'ride', 'walk', 'ride']],
      );
      deepEq(
        [
          a.leave,
          a.arrive,
          a.off?.why,
          a.off?.ride.from,
          a.rides[0].late,
          a.rides[0].quay,
          a.rides[0].planned,
          a.rides[0].label,
        ],
        [T - 60, T + 3950, 'missed', 'Olten', 4, '7', '4', 'IC 8'],
      );
      assert(a.walk && whenOf(a, T - 600).word === 'Leave at');
      refresh = async () =>
        create(PB.RefreshResponseSchema, { realtime: true, trips: [{ tripId: 'second', serviceDate: date }] });
      await rejects(card.refresh(T - 500, current));
      refresh = async () => create(PB.RefreshResponseSchema, { realtime: true });
      await rejects(card.refresh(T - 400, current));
      const known = asked.at(-1)![0].legs[1].kind;
      assert(known.case === 'ride' && known.value.lastDep === T + 240 && known.value.dep === T);
      deepEq(card.says(T - 400), a, 'no news keeps the delay, platform and assessment');
      const pending = defer<PB.RefreshResponse>();
      refresh = () => pending.p;
      let here = true;
      const p = card.refresh(T - 300, () => here);
      here = false;
      pending.res(live(11));
      await p;
      deepEq(card.says(T - 300), a, 'a removed or re-saved card ignores late replies');
    } finally {
      useBackend(null);
    }
  },
);
await testAsync(
  'a confirmed delay survives reload. Partial news cannot freshen the missing ride or loop on storage',
  async () => {
    useBackend(memStorage());
    const s = { ...saved(), snapshot: snapshot(trip()) },
      full = live(4);
    full.trips.push(
      create(PB.TripSchema, {
        tripId: 'second',
        serviceDate: date,
        calls: [
          { seq: 3, dep: T + 1800, quay: { stationName: 'Olten' } },
          { seq: 4, arr: T + 3950, quay: { stationName: 'Zürich HB' } },
        ],
      }),
    );
    SAVED_JOURNEYS.KEY.set([s]);
    let writes = 0;
    const off = SAVED_JOURNEYS.KEY.onChange(() => writes++);
    try {
      const card = savedTimes(s);
      refresh = async () => full;
      await card.refresh(T - 600, current);
      const read = () => SAVED_JOURNEYS.list((T - 500) * 1000)[0],
        reopened = savedTimes(read());
      deepEq(card.saved, read());
      eq(read().arr, T + 3950);
      deepEq(reopened.says(T - 500), card.says(T - 500));
      assert(!isDue(reopened.says(T - 599), reopened, T - 599));
      await reopened.refresh(T - 500, current);
      const zero = live(11),
        wrongCount = live(11),
        unrelated = live(11);
      zero.said[0].leave = 0;
      wrongCount.said[0].rides.pop();
      unrelated.trips[0].tripId = 'another';
      for (const reply of [zero, wrongCount, { ...live(11), realtime: false }, unrelated, { ...live(11), trips: [] }]) {
        refresh = async () => reply;
        await rejects(reopened.refresh(T - 450, current));
      }
      deepEq([reopened.asked, reopened.heard], [T - 500, T - 500]);
      eq(writes, 1, 'unchanged or unconfirmed answers do not notify storage listeners');
      deepEq(reopened.says(T - 500), card.says(T - 500));
      const partial = live(4);
      partial.trips = [structuredClone(full.trips[1])];
      partial.trips[0].calls[1].arr = partial.said[0].arrive = T + 4000;
      refresh = async () => partial;
      await reopened.refresh(T - 400, current);
      const again = savedTimes(read()),
        view = again.says(T - 400);
      deepEq([writes, view.rides[0].late, view.arrive, again.heard, again.asked], [2, 4, T + 4000, T - 500, T - 400]);
    } finally {
      off();
      useBackend(null);
    }
  },
);
await testAsync('a timetable-only card retries missing observations until a ride is heard from', async () => {
  const card = savedTimes({ ...saved(), snapshot: snapshot(trip()) });
  let now = T - 600;
  const q = questions({ secs: () => now, passes: () => true });
  const ask = () => q.ask('a', () => card.refresh(now, current));
  refresh = async () => ({ ...live(11), trips: [] });
  eq(await ask(), null);
  deepEq([q.next(['a']), q.isSaid('a'), card.asked], [2, false, null]);
  now += 2;
  eq(await ask(), null);
  deepEq([q.next(['a']), q.isSaid('a'), card.heard], [6, true, null]);
  now += 6;
  refresh = async () => live(4);
  await ask();
  deepEq([q.isSaid('a'), card.asked, card.says(now).rides[0].late], [false, now, 4]);
});
test('the walk via a place before the first ride can be tight or missed unless starting at the station', () => {
  const j = trip(),
    walk = j.legs[0].kind;
  if (walk.case !== 'walk') throw new Error('missing first walk');
  walk.value.kind = PB.WalkKind.TO_VIA;
  for (const level of [PB.ChangeLevel.TIGHT, PB.ChangeLevel.MISSED]) {
    j.said!.first = create(PB.SaidChangeSchema, { level });
    const s = { ...saved(), snapshot: snapshot(j) };
    const before = whenSaved(s, T - 600);
    if (level === PB.ChangeLevel.TIGHT) assert(before.tight && !before.off);
    else deepEq([before.off?.why, before.off?.ride.from], ['missed', 'Bern']);
    for (const clear of [whenSaved(s, T + 60), whenSaved({ ...s, snapshot: snapshot(j, true) }, T - 600)])
      assert(!clear.tight && !clear.off);
  }
});
await testAsync('a pending reply cannot overwrite deletion, re-save or timetable renewal', async () => {
  useBackend(memStorage());
  try {
    const s = { ...saved(), snapshot: snapshot(trip()) };
    for (const newer of [[], [{ ...s, t: 2 }], [{ ...s, snapshot: snapshot(trip('renewed')) }]]) {
      SAVED_JOURNEYS.KEY.set([s]);
      const pending = defer<PB.RefreshResponse>();
      refresh = () => pending.p;
      const p = savedTimes(s).refresh(T - 600, current);
      SAVED_JOURNEYS.KEY.set(newer);
      const before = SAVED_JOURNEYS.KEY.get();
      pending.res(live(11));
      await p;
      deepEq(SAVED_JOURNEYS.KEY.get(), before);
    }
  } finally {
    useBackend(null);
  }
});
await testAsync(
  'a delay already known at save survives reopening. A saved station starts at the platform',
  async () => {
    const card = savedTimes({ ...saved(), snapshot: snapshot(trip(), true, live(5)) });
    const view = card.says(T - 600);
    deepEq([view.walk, view.leave, view.rides[0].late, view.rides[0].quay], [false, T + 300, 5, '7']);
    refresh = async () => create(PB.RefreshResponseSchema, { realtime: true });
    await rejects(card.refresh(T - 600, current));
    const leg = asked.at(-1)![0].legs[1].kind;
    assert(leg.case === 'ride' && leg.value.lastDep === T + 300 && leg.value.lastAt === T - 900 && leg.value.dep === T);
  },
);
await testAsync('a reissued trip ID is recovered once by wanted, never best or a network request', async () => {
  const missing = Object.assign(new Error('unknown'), { code: 5 });
  refresh = async () => {
    throw missing;
  };
  useBackend(memStorage());
  try {
    for (const found of [false, true]) {
      const s = { ...saved(), snapshot: snapshot(trip()) },
        card = savedTimes(s);
      SAVED_JOURNEYS.KEY.set([s]);
      const before = SAVED_JOURNEYS.KEY.get()[0];
      plans.length = 0;
      planned = create(PB.PlanResponseSchema, {
        journeys: [trip('different'), trip('reissued')],
        choice: { best: 'different', wanted: found ? 'reissued' : undefined },
      });
      unavailable = true;
      try {
        await card.refresh(T - 700, current).catch((error: Error) => eq(error.message, 'offline'));
        assert(card.available, 'a temporary failure must not consume the exact renewal');
      } finally {
        unavailable = false;
      }
      await card.refresh(T - 600, current);
      eq(card.available, found, 'only an exact replacement can be refreshed again');
      const renewed = SAVED_JOURNEYS.KEY.get()[0];
      deepEq(renewed, { ...before, snapshot: found ? snapshot(trip('reissued')) : s.snapshot });
      if (found) {
        deepEq([card.asked, card.heard], [null, null]);
        assert(isDue(card.says(T - 600), card, T - 600), 'the new trip IDs need their first live check now');
      }
      await card.refresh(T - 500, current);
      assert(!card.available && !card.says(T - 500).rides.length, 'an unknown service falls back to the written trip');
      const r = asked.at(-1)![0].legs[1].kind;
      assert(r.case === 'ride' && r.value.tripId === (found ? 'reissued' : 'original'));
      deepEq([plans.length, plans[0].choose?.wanted?.rides], [1, s.j.rides]);
    }
  } finally {
    useBackend(null);
  }
});
test('missing, damaged or walking-only snapshots keep the written fallback and make no request', () => {
  for (const data of [
    undefined,
    'bad',
    snapshot(create(PB.JourneySchema, { legs: [{ kind: { case: 'walk', value: { durationS: 300 } } }] })),
  ]) {
    const s = { ...saved(), snapshot: data },
      card = savedTimes(s);
    assert(!card.available);
    deepEq([card.says(T).leave, card.says(T).arrive, card.says(T).rides], [s.dep, s.arr, []]);
  }
});
group('What a card says');
test('when it leaves: in minutes when it is near, else the time and the day', () => {
  const when = (min: number, s = saved()) => {
    const now = T - min * MIN;
    return whenOf(whenSaved(s, now), now);
  };
  deepEq(when(12), { word: 'Leaves in', min: 12 });
  deepEq(when(0), { word: 'Leaves in', min: 0 });
  deepEq(when(120), { word: 'Leaves at', at: T, day: null });
  deepEq(when(24 * 60), { word: 'Leaves at', at: T, day: 'tomorrow' });
  const walk = { ...saved(), snapshot: snapshot(trip()) };
  deepEq(when(17, walk), { word: 'Leave in', min: 12 }, 'it begins on foot: it is you who leaves');
  deepEq(
    [when(-1), when(-66)],
    [
      { word: 'Left at', at: T },
      { word: 'Arrived', at: T + 65 * MIN },
    ],
  );
});
group('Which are shown, and where');
const card = (id: string, inH: number, pinned = false, now = T): SavedCard => {
  const s = saved(id, now + inH * H);
  return { s, says: whenSaved(s, now), pinned };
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
group('Removed, and back');
test('"Undo" brings the very journey back, and not twice', () => {
  useBackend(memStorage());
  try {
    const now = (T - H) * 1000,
      [a, b] = [saved('a'), { ...saved('b', T + H), j: { ...saved().j, rides: 'st:z|1|st:b|1' } }];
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
      SAVED_JOURNEYS.restore({ ...a, id: 'old', arr: T - 9 * H, j: { ...a.j, rides: 'st:o|1|st:b|1' } }, now),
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
    'Tight connection',
    'Live times unavailable',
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
