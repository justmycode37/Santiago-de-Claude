// The page Now of the new look (docs/look-13.md): which places get a card and in what order, what a card says, when it is asked again, pins, swipes and
// the boards nearby. The cases are those of the iPhone app's NowModelTests, HereLookTests, NearbyBoardTests, MinuteTicksTests and LastWayTests.
//   node apps/web/tests/test_look_now.mts
import fs from 'node:fs';
import { RefreshFlow } from '../src/refresh-flow.ts';
import path from 'node:path';
import type { BoardDeparture } from '../src/engine-departures.ts';
import { SAVED_PLACES, type SavedPlace } from '../src/saved-places.ts';
import { SEARCH_HISTORY, type HistoryEntry, type HistoryItem, type HistoryPlace } from '../src/search-history.ts';
import {
  LOOK_REST_S,
  LOOK_S,
  boardNext,
  boardShown,
  cleanAnswers,
  hereLook,
  hereNote,
  isDue,
  isGoodFix,
  isWalk,
  keyMeans,
  knownOf,
  lastWaySays,
  minutesTo,
  nextOption,
  nextTick,
  otherDay,
  questions,
  shownOf,
  stillGood,
  type Answer,
  type Fix,
  type NearbyBoard,
  type NowOption,
  type Place,
} from '../src/shell/now-rules.ts';
import { BOARDS_KEY, boardsHeld, boardsStillGood, boardsToKeep, cleanBoards } from '../src/shell/now-kept.ts';
import * as nowForget from '../src/now-forget.ts';
import { swipeBegins, swipeRules } from '../src/shell/now-swipe.ts';
import {
  NOW_PINS,
  PINS_KEY,
  keepingOrder,
  pinList,
  takeAway,
  target,
  targets,
  type NowPin,
  type NowTarget,
} from '../src/shell/now-targets.ts';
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
  withRules,
  withMocks,
  sayer,
} from './test-util.mts';

withRules();
await (await import('../src/rules.ts')).loadRules();

const bern: LngLat = [7.439, 46.949],
  now = 1_766_484_000_000;
const place = (title: string, lat: number, lon: number): HistoryPlace => ({
  title,
  sub: '',
  kind: 'station',
  origin: 'kante',
  ll: [lon, lat],
  kanteId: `st:${title}`,
});
const home = place('Home street', 46.9527, 7.4325),
  work = place('Work street', 46.9466, 7.4641),
  zurich = place('Zürich HB', 47.3779, 8.5403),
  thun = place('Thun', 46.7549, 7.6295),
  here = place('Bern', 46.9488, 7.4391);
const SAVED: SavedPlace[] = [
  { id: 'h', role: 'home', p: home, t: 1 },
  { id: 'w', role: 'work', p: work, t: 1 },
  { id: 'f', role: 'fav', p: thun, t: 1 },
];
const entry = (id: string, item: HistoryItem, uses: number, hoursAgo = 1): HistoryEntry => ({
  ...item,
  id,
  t: now - hoursAgo * 3_600_000,
  s: uses,
});
const at = (p: HistoryPlace): HistoryItem => ({ k: 'p', p });
const pinOf = (t: NowTarget): NowPin => ({ kind: t.kind, ...(t.kind === 'route' && { p: t.to }) });
const cards = ({
  pins = [],
  saved = SAVED,
  journeys,
  history = [],
  from = bern,
  hour = 9,
}: {
  pins?: NowTarget[];
  saved?: SavedPlace[];
  journeys?: HistoryPlace[];
  history?: HistoryEntry[];
  from?: LngLat;
  hour?: number;
} = {}) =>
  targets({
    pins: pins.map(pinOf),
    saved,
    journeys,
    history,
    here: from,
    hour,
    now,
    hourOf: (t) => (((9 - Math.floor((now - t) / 3_600_000)) % 24) + 24) % 24,
  });
const ids = (l: readonly NowTarget[]) => l.map((t) => t.id),
  kinds = (l: readonly NowTarget[]) => l.map((t) => t.kind);
const route = (p: HistoryPlace) => target('route', { of: 'history', id: '1' }, p),
  homeCard = target('home', { of: 'place', id: 'h' }, home);

group('Which places have a card');
test('work first in the morning, home first later; none for where you are, not as a route either', () => {
  deepEq(
    [8, 17, 1].map((hour) => kinds(cards({ hour }))),
    [
      ['work', 'home'],
      ['home', 'work'],
      ['home', 'work'],
    ],
  );
  deepEq(kinds(cards({ from: work.ll })), ['home']);
  deepEq(kinds(cards({ from: work.ll, history: [entry('1', at(work), 9)] })), ['home']);
});
test('what is searched most; at the end of a route the way back; none for where a saved journey goes, but Home, Work and what is pinned stay', () => {
  const history = [entry('1', at(thun), 5), entry('2', { k: 'j', from: here, to: zurich }, 9)],
    journeys = [zurich];
  deepEq(ids(cards({ history })), ['work', 'home', 'route:st:Zürich HB', 'route:st:Thun']);
  deepEq(
    cards({ saved: [], history: [history[1]], from: zurich.ll }).map((c) => c.to.title),
    ['Bern'],
  );
  deepEq(ids(cards({ history, journeys })), ['work', 'home', 'route:st:Thun']);
  deepEq(ids(cards({ history, journeys, pins: [route(zurich)] })), [
    'route:st:Zürich HB',
    'work',
    'home',
    'route:st:Thun',
  ]);
  deepEq(cards({ history, journeys, pins: [route(zurich)] })[0].source, { of: 'history', id: '2' });
  deepEq(ids(cards({ journeys: [work, home] })), ['work', 'home']);
});
test('once is not usual, a category is no place, and a route of this time of day goes first', () => {
  eq(
    cards({
      saved: [],
      history: [entry('1', at(thun), 1), entry('2', { k: 'c', key: 'restaurants', label: 'Restaurants' }, 9)],
    }).length,
    0,
  );
  deepEq(
    cards({
      saved: [],
      history: [entry('1', at(zurich), 5, 7), entry('2', { k: 'j', from: here, to: thun }, 3, 24)],
    }).map((c) => c.to.title),
    ['Thun', 'Zürich HB'],
  );
});
test('at most four, each place once, and they keep their places while they are looked at', () => {
  const t = cards({
    history: [
      ...Array.from({ length: 6 }, (_, i) => entry(`${i}`, at(place(`P${i}`, 47, 8 + i / 10)), 4)),
      entry('z', at(home), 9),
    ],
  });
  deepEq([t.length, new Set(ids(t)).size], [4, 4]);
  const morning = cards({ hour: 11 }),
    later = cards({ history: [entry('1', at(thun), 5)], hour: 12 });
  deepEq(ids(later), ['home', 'work', 'route:st:Thun']);
  deepEq(ids(keepingOrder(morning, later)), ['work', 'home', 'route:st:Thun']);
  deepEq(ids(keepingOrder(later, cards({ saved: [SAVED[0]] }))), ['home']);
});

group('Pinned');
test('above all others at any hour, never left out, also without the history', () => {
  for (const hour of [8, 17]) {
    const t = cards({
      pins: [route(thun), homeCard],
      history: [entry('1', at(thun), 5), entry('2', at(zurich), 9)],
      hour,
    });
    deepEq(ids(t), ['route:st:Thun', 'home', 'work', 'route:st:Zürich HB']);
    deepEq(
      t.map((c) => c.pinned),
      [true, true, false, false],
    );
    deepEq(t[0].source, { of: 'history', id: '1' });
  }
  deepEq(
    cards({ pins: [route(thun)] }).map((c) => c.source),
    [{ of: 'pin' }, { of: 'place', id: 'w' }, { of: 'place', id: 'h' }],
  );
  const many = Array.from({ length: 6 }, (_, i) => place(`P${i}`, 47, 8 + i / 10));
  deepEq(ids(cards({ pins: many.slice(0, 3).map(route) })), ['route:st:P0', 'route:st:P1', 'route:st:P2', 'work']);
  deepEq(
    cards({ pins: many.map(route) }).map((c) => c.to),
    many,
  );
});
test("none where you are; a pinned place that is Home by now is Home's; a pin moves its card up at once", () => {
  const both = [route(thun), homeCard];
  deepEq(
    [ids(cards({ pins: both, from: thun.ll })), ids(cards({ pins: both, from: home.ll }))],
    [
      ['home', 'work'],
      ['route:st:Thun', 'work'],
    ],
  );
  deepEq(
    [
      ids(cards({ pins: [route(home)], hour: 8 })),
      ids(cards({ pins: [route(home)], from: home.ll })),
      ids(cards({ pins: [homeCard], saved: [] })),
    ],
    [['home', 'work'], ['work'], []],
  );
  deepEq(ids(keepingOrder(cards({ hour: 11 }), cards({ pins: [homeCard], hour: 11 }))), ['home', 'work']);
});
test('pinned it is the same card, though a pin keeps fewer places after the point', () => {
  const history = [
      entry('1', at({ title: 'Weg 1', sub: '', kind: 'address', origin: 'address', ll: [7.6000451, 46.7000499] }), 5),
    ],
    [was] = cards({ saved: [], history });
  const [pinned] = cards({ pins: [was], saved: [], history });
  deepEq([pinned.pinned, pinned.id, pinned.source], [true, was.id, { of: 'history', id: '1' }]);
});
const stored = (fn: (s: ReturnType<typeof memStorage>) => void) => {
  const s = memStorage();
  useBackend(s);
  try {
    fn(s);
  } finally {
    useBackend(null);
  }
};
test('kept in their order, the last one first; Undo puts one back in its place, and once', () =>
  stored((s) => {
    for (const t of [route(thun), homeCard, route(zurich)]) NOW_PINS.add(t);
    const all = pinList();
    deepEq(
      all.map((p) => p.p?.title ?? p.kind),
      ['Zürich HB', 'home', 'Thun'],
    );
    const gone = NOW_PINS.remove(homeCard);
    eq(pinList().length, 2);
    NOW_PINS.restore(gone);
    NOW_PINS.restore(gone);
    deepEq(pinList(), all);
    // the same place under another name, pinned again before "Undo"
    const old = NOW_PINS.remove(route(thun));
    NOW_PINS.add(route({ ...thun, title: 'Thun, Bahnhof', kanteId: undefined }));
    NOW_PINS.restore(old);
    deepEq(
      pinList().flatMap((p) => p.p?.title ?? []),
      ['Thun, Bahnhof', 'Zürich HB'],
    );
    // what is none is left out, and the others stay
    s.setItem(
      PINS_KEY.name,
      '{"v":1,"items":[{"kind":"route"},{"kind":"work"},{"kind":"moon"},{"kind":"route","p":{"title":"X","sub":"","kind":"station","origin":"kante","ll":[7,999]}}]}',
    );
    deepEq(
      pinList().map((p) => p.kind),
      ['work'],
    );
  }));
test('Remove takes away what a card was made of, and Undo brings it back', () =>
  stored((s) => {
    s.setItem(SAVED_PLACES.KEY.name, JSON.stringify({ v: 1, items: SAVED }));
    const back = takeAway(homeCard);
    deepEq(
      SAVED_PLACES.list().map((e) => e.id),
      ['w', 'f'],
    );
    eq(back(), true);
    deepEq(
      SAVED_PLACES.list()
        .map((e) => e.role)
        .sort(),
      ['fav', 'home', 'work'],
    );
    const again = takeAway(homeCard);
    SAVED_PLACES.setRole('home', zurich);
    eq(again(), false, 'another Home has its place');
    const history = [
      entry('2', { k: 'j', from: here, to: thun }, 3),
      entry('1', at(thun), 5, 2),
      entry('3', at(zurich), 5, 3),
    ];
    s.setItem(SEARCH_HISTORY.KEY.name, JSON.stringify({ v: 1, items: history }));
    const undo = takeAway(route(thun));
    deepEq(
      SEARCH_HISTORY.list().map((e) => e.id),
      ['3'],
      'a place goes with its trips',
    );
    eq(undo(), true);
    deepEq(
      SEARCH_HISTORY.list().map((e) => e.id),
      ['2', '1', '3'],
    );
    eq(takeAway({ ...route(thun), source: { of: 'pin' } })(), true);
    deepEq(SEARCH_HISTORY.count(), 3, 'a pin alone: the history had no part in it');
  }));

group('Swiped');
test('what comes of a swipe', () => {
  const card = swipeRules(350, true),
    address = swipeRules(350, false);
  const end = (r: typeof card, start: number, moved: number, speed = 0) => r.rest(r.at(start, moved), speed);
  deepEq([end(card, 0, -20), end(card, 0, -60), end(card, 0, -220)], ['closed', 'open', 'deleted']);
  deepEq([end(card, 0, -60, -700), end(card, 0, -60, -1600)], ['open', 'deleted'], 'a flick, not every quick swipe');
  deepEq(
    [end(address, 0, -60), end(address, 0, -340), end(address, 0, -60, -3000)],
    ['open', 'open', 'open'],
    'a saved address goes only with the bin',
  );
  deepEq([end(card, 0, 40), end(card, 0, 90), end(card, 0, 40, 700)], ['closed', 'pinned', 'pinned']);
  deepEq([end(card, 0, 90, -500), end(card, 0, -220, 900)], ['closed', 'open'], 'taken back at the last moment');
  deepEq(
    [end(card, -84, 10), end(card, -84, 60), end(card, -84, 300, 900), end(card, -84, -130)],
    ['open', 'closed', 'closed', 'deleted'],
  );
  assert(-address.at(0, -340) <= 150, 'it gets heavy');
});
test("which movements are the card's: not the page's scrolling, and not the browser's from either edge", () => {
  const begins = (dx: number, dy = 0, from = 200, open = false) => swipeBegins(dx, dy, { from, width: 400, open });
  deepEq(
    [begins(60), begins(-60), begins(-300, 100), begins(60, 60), begins(10, 300)],
    [true, true, true, false, false],
  );
  deepEq(
    [begins(300, 0, 23), begins(300, 0, 25), begins(-300, 0, 23), begins(-300, 0, 380), begins(-300, 0, 375)],
    [false, true, true, false, true],
  );
  eq(begins(300, 0, 10, true), true, 'an open one closes from anywhere');
});

group('Connections');
const option = (leave: number, arrive: number): NowOption => ({
    leave,
    arrive,
    line: { category: 'B', number: '10', operator: '', to: '' },
    late: 0,
    changes: 0,
  }),
  foot = (leave: number, arrive: number): NowOption => ({ leave, arrive, late: 0, changes: 0 });
test('the first to arrive of those that can be reached, and of two together the later start', () => {
  const all = [option(100, 900), option(200, 800), option(300, 800), option(600, 1500)];
  deepEq(
    [0, 320, 340, 700].map((t) => nextOption(all, t)?.leave),
    [300, 300, 600, undefined],
  );
  deepEq(
    [330, 330.05].map((t) => nextOption(all, t)?.i),
    [2, 3],
  );
  eq(nextOption(all, 340)?.i, 3);
});
test('a walk leaves whenever you do', () => {
  const later = nextOption([foot(0, 600)], 300);
  deepEq([later?.leave, later?.arrive], [300, 900]);
  eq(nextOption([foot(0, 600), option(400, 800)], 300)?.arrive, 800, 'the bus is there first');
  eq(isDue([foot(0, 600)], { asked: 0, now: 60 }), false);
  eq(isWalk(foot(0, 1)), true);
});
test('minutes are rounded down, to the minute it is in; an hour before the time of day says more', () =>
  deepEq(
    [minutesTo(119, 0), minutesTo(59, 0), minutesTo(340, 60.05), minutesTo(-20, 0), minutesTo(3600, 0)],
    [1, 0, 3, 0, null],
  ));
test('when it is asked again', () => {
  const all = [option(100, 900)],
    far = [option(1000, 1900)];
  deepEq(
    [
      isDue([], { asked: null, now: 0 }),
      isDue(all, { asked: 0, now: 60 }),
      isDue(all, { asked: 0, now: 90 }),
      isDue([option(10, 900)], { asked: 0, now: 50 }),
      isDue([], { asked: 0, now: 50 }),
      isDue(all, { asked: 500, now: 100 }),
    ],
    [true, false, true, true, false, true],
  );
  deepEq(
    [
      isDue(far, { asked: 0, tried: 0, moved: 250, now: 16 }),
      isDue(far, { asked: 0, tried: 10, moved: 900, now: 16 }),
      isDue([], { asked: null, tried: 0, now: 19 }),
      isDue([], { asked: null, tried: 0, now: 20 }),
      isDue(far, { asked: 0, tried: 0, moved: 150, now: 60 }),
    ],
    [true, false, false, true, false],
  );
});

group('What a card says');
const bus = option(1000, 1900),
  away: LngLat = [7.439, 46.952],
  far = zurich.ll;
const says = ({
  asked = 0,
  from = bern,
  known = bern,
  now: t = 60,
  none = false,
  ...o
}: {
  asked?: number | null;
  from?: LngLat;
  known?: LngLat | null;
  now?: number;
  none?: boolean;
  failed?: boolean;
  place?: Place;
  online?: boolean;
} = {}) => {
  const s = shownOf(none ? [] : [bus], { asked, from, here: known, now: t, ...o });
  return s.says === 'option' ? [s.option.leave, s.note?.why ?? null, s.dim] : s.says;
};
test('answers say their age, and one for somewhere else is pale or gone', () => {
  deepEq(
    [says(), says({ now: 200 }), says({ known: null }), says({ online: false }), says({ failed: true })],
    [
      [1000, null, false],
      [1000, 'old', false],
      [1000, 'old', false],
      [1000, 'offline', false],
      [1000, 'failed', false],
    ],
  );
  deepEq(
    [says({ from: away }), says({ from: far }), says({ from: far, online: false })],
    [[1000, null, true], 'searching', 'offline'],
  );
});
test('from a rough place no minutes are promised, but an answer from inside the circle stays, pale', () => {
  const rough: Place = { is: 'rough', at: bern, within: 800 },
    elsewhere: Place = { is: 'rough', at: far, within: 800 };
  deepEq(
    [
      says({ known: null, place: rough }),
      says({ known: null, place: elsewhere }),
      says({ known: null, place: rough, none: true }),
      says({ place: rough }),
    ],
    [[1000, 'old', true], 'rough', 'rough', [1000, null, false]],
  );
});
test('without an answer', () => {
  const none = { none: true, asked: null };
  deepEq(
    [
      says({ ...none, known: null, place: { is: 'missing' } }),
      says({ ...none, known: null }),
      says(none),
      says({ ...none, failed: true }),
      says({ ...none, known: null, online: false }),
      says({ none: true }),
      says({ now: 2000 }),
    ],
    ['notFound', 'finding', 'searching', 'failed', 'offline', 'noWay', 'searching'],
  );
});
test('kept answers: those whose connections have gone and those that are none are left out', () => {
  const a = (options: NowOption[], asked = 0): Answer => ({
      options,
      asked,
      from: bern,
      to: { ll: thun.ll, kanteId: thun.kanteId },
    }),
    all = {
      gone: a([option(100, 900), option(200, 800)]),
      ahead: a([option(100, 900), option(5000, 6000)]),
      walk: a([foot(0, 600)]),
    };
  deepEq(
    [220, 1000].map((t) => Object.keys(stillGood(all, t))),
    [
      ['gone', 'ahead', 'walk'],
      ['ahead', 'walk'],
    ],
  );
  const last = 2 ** 32 - 1,
    noon = 1_796_727_600,
    sound = {
      ride: a([{ ...option(noon + 600, noon + 4000), late: 4, changes: 2, quay: { label: 'U', planned: 'T' } }], noon),
      early: a([{ ...option(noon + 600, noon + 4000), late: -2, changes: 0 }], noon),
      walk: a([foot(noon, noon + 5400.5)], noon),
      ends: a([option(0, last)]),
    };
  const not = [
    a([option(1e300, noon)]),
    a([option(noon, -5)]),
    a([option(noon, last + 1)]),
    a([option(noon, noon + 9)], -1),
    a([option(noon, noon + 9)], 1e300),
    a([foot(0, last)]),
    a([foot(last, 0)]),
    a([{ ...bus, changes: -9 }]),
    a([bus, option(noon, 1e300)]),
    { ...a([bus]), from: [7, 99] },
    { ...a([bus]), to: undefined },
    { ...a([bus]), to: { ll: [7, 99] } },
    null,
    5,
  ];
  deepEq(
    cleanAnswers(JSON.parse(JSON.stringify({ ...sound, ...Object.fromEntries(not.map((x, i) => [`not ${i}`, x])) }))),
    sound,
  );
  deepEq(cleanAnswers('x'), {});
});
test('Home at another address: nothing of the way to the old one is left, on the card or kept', () => {
  const old = { target: homeCard, options: [option(1000, 2000)], ways: ['way'], asked: 5, from: bern },
    none = { options: [], ways: [], asked: null, from: null };
  const kept: Answer = { options: old.options, asked: 5, from: bern, to: { ll: home.ll, kanteId: home.kanteId } },
    near: HistoryPlace = { ...home, ll: [home.ll[0] + 0.0001, home.ll[1]] };
  deepEq(
    [home, near].map((to) => knownOf(to, old, kept)),
    [0, 1].map(() => ({ options: old.options, ways: ['way'], asked: 5, from: bern, isMoved: false })),
  );
  deepEq(
    [knownOf(zurich, old, kept), knownOf({ ll: home.ll }, old)],
    [0, 1].map(() => ({ ...none, isMoved: true })),
  );
  deepEq(
    [knownOf(home, null, kept), knownOf(zurich, null, kept)],
    [
      { ...none, options: old.options, asked: 5, from: bern, isMoved: false },
      { ...none, isMoved: false },
    ],
    'set anew without a connection',
  );
});
test('Delete is for the card the keyboard is on, P also for the one under the mouse', () => {
  const means = (key: string, keyboard: string | null, mouse: string | null) => {
    const m = keyMeans(key, { keyboard, mouse });
    return m && `${m.does} ${m.id}`;
  };
  deepEq(
    ['Delete', 'Backspace', 'p', 'P', 'x'].map((k) => means(k, null, 'home')),
    [null, null, 'pin home', 'pin home', null],
  );
  deepEq(
    ['Delete', 'Backspace', 'p'].map((k) => means(k, 'work', 'home')),
    ['remove work', 'remove work', 'pin work'],
  );
});
test('a time of another day says so', () => {
  const at = (iso: string) => Date.parse(iso) / 1000,
    late = at('2026-12-26T22:30:00+01:00');
  deepEq(
    ['2026-12-26T23:59:00+01:00', '2026-12-27T00:05:00+01:00', '2026-12-28T06:00:00+01:00'].map((t) =>
      otherDay(at(t), late),
    ),
    [null, 'tomorrow', 'Mon 28 Dec'],
  );
});

group('Where you are');
const fix = (accuracy: number, age = 0): Fix => ({ at: bern, accuracy, age });
test('every second for half a minute only, then it is said; a good place ends it', () => {
  const look = hereLook(),
    seen: [number, string][] = [];
  for (let t = 1000; t < 1330; ) {
    const p = look.look(null, t);
    seen.push([t - 1000, p.is]);
    t += p.is === 'looking' ? LOOK_S : LOOK_REST_S;
  }
  eq(seen.filter(([t, is]) => t < 30 && is === 'looking').length, 30);
  assert(
    seen.filter(([t]) => t >= 30).every(([t, is], i) => t === 30 + 15 * i && is === 'missing'),
    JSON.stringify(seen.slice(28)),
  );
  const l = hereLook();
  deepEq(
    [
      l.look(null, 0),
      l.look(null, 40),
      l.look(fix(10), 41),
      l.look(null, 500),
      l.look(null, 530),
      (l.begin(), l.look(null, 531)),
    ].map((p) => p.is),
    ['looking', 'missing', 'exact', 'looking', 'missing', 'looking'],
  );
});
test('a rough place after half a minute; one of hours ago or as wide as the country is none', () => {
  const after = (f: Fix) => {
    const l = hereLook();
    l.look(f, 0);
    return l.look(f, 30);
  };
  deepEq(after(fix(1500)), { is: 'rough', at: bern, within: 1500 });
  deepEq(
    [fix(4000, 3600), fix(80_000), fix(-1)].map((f) => after(f).is),
    ['missing', 'missing', 'missing'],
  );
  deepEq([fix(10), fix(10, 121), fix(500), null].map(isGoodFix), [true, false, false, false]);
});
test('what is missing is said once', () => {
  const circle: Place = { is: 'rough', at: bern, within: 800 },
    note = (p: Place, { known = false, rough = false, sought = false, online = true } = {}) =>
      hereNote(known, p, { rough, sought, online });
  deepEq(
    [
      note(circle),
      note(circle, { rough: true }),
      note({ is: 'missing' }),
      note({ is: 'missing' }, { sought: true }),
      note({ is: 'looking' }, { sought: true }),
      note({ is: 'looking' }, { online: false }),
      note(circle, { known: true }),
      note({ is: 'exact' }),
    ],
    ['rough', null, 'missing', null, 'finding', null, null, null],
  );
});

group('A question without an answer');
const asking = (answers: (string | Error)[]) => {
  let t = 100,
    asked = 0;
  const q = questions({ secs: () => t, passes: (e) => (e as Error).message !== 'refused' });
  const ask = () =>
    q.ask('a', async () => {
      const a = answers[asked++];
      if (typeof a === 'string') return a;
      throw a;
    });
  return {
    q,
    ask,
    wait: (s: number) => {
      t += s;
    },
    asked: () => asked,
  };
};
const slow = () => new Error('too slow');
await testAsync('a first failure is not said, and it is asked again by itself after a pause that grows', async () => {
  const { q, ask, wait } = asking([slow(), slow(), slow(), 'board']);
  eq(await ask(), null);
  deepEq(
    [q.isFailing('a'), q.isSaid('a'), q.isSaid('a', false), q.isDue('a'), q.next(['a'])],
    [true, false, true, false, 2],
  );
  wait(2);
  deepEq([q.isDue('a'), q.next(['a', 'b'])], [true, 0]);
  await ask();
  deepEq([q.isSaid('a'), q.isDue('a'), q.next(['a'])], [true, false, 6]);
  wait(6);
  await ask();
  deepEq([q.isSaid('a'), q.next(['a'])], [true, Infinity], 'then only in the usual rhythm');
  deepEq(await ask(), { answer: 'board' });
  deepEq([q.isFailing('a'), q.isSaid('a', false), q.next(['a'])], [false, false, Infinity]);
});
await testAsync('a refusal is said at once and not asked again; "Try again" begins anew', async () => {
  const { q, ask } = asking([new Error('refused'), slow()]);
  await ask();
  deepEq([q.isSaid('a'), q.next(['a'])], [true, Infinity]);
  q.forget('a');
  await ask();
  deepEq([q.isSaid('a'), q.next(['a'])], [false, 2]);
});
await testAsync('while it is on its way it is not due, and only the newest question counts', async () => {
  let fail = (_: Error) => {},
    t = 0;
  const q = questions({ secs: () => t, passes: () => true });
  const old = q.ask(
    'a',
    () =>
      new Promise<string>((_, no) => {
        fail = no;
      }),
  );
  deepEq([q.isDue('a'), q.next(['a'])], [false, Infinity]);
  deepEq(await q.ask('a', async () => 'new'), { answer: 'new' });
  fail(slow());
  deepEq([await old, q.isFailing('a'), q.next(['a'])], [null, false, Infinity]);
});

await testAsync('a cancelled or forgotten card cannot save an answer after the same key is reused', async () => {
  let release!: () => void, signal!: AbortSignal;
  const q = questions({ secs: () => 50, passes: () => true });
  const pending = () =>
    q.ask(
      'home',
      (s) => {
        signal = s;
        return new Promise<string>((done) => {
          release = () => done('old');
        });
      },
      () => true,
    );
  const old = pending();
  assert(!q.due('home', true, true));
  q.forget('home');
  assert(signal.aborted);
  deepEq(
    await q.ask(
      'home',
      async () => 'new',
      () => false,
    ),
    { answer: 'new', store: false },
  );
  release();
  eq(await old, null);
  const left = pending();
  deepEq(q.cancel(), ['home']);
  assert(signal.aborted);
  release();
  eq(await left, null);
  assert(!q.isFailing('home'));
  assert(!q.due('home', true, false));
  assert(q.due('home', true, true));
});
test('a local departure board refreshes offline, keeps old data on failure and wakes on reconnect', () => {
  let now = 1;
  const slot = new RefreshFlow('board', () => now);
  assert(!slot.start({ hidden: true, force: true }));
  const first = slot.start({ offline: true })!;
  assert(first.finish(true, { allowStore: true })?.store);
  now = 30;
  eq(slot.view()?.wait, 1);
  now = 31;
  const failure = slot.start({ offline: true })!.finish(false, { allowStore: true });
  assert(failure?.stale && !failure.store);
  eq(slot.view({ reconnect: true })?.wait, 0);
});
group('From here, and the clock');
const T0 = 1_766_484_000,
  dep = (i: number, min: number) =>
    ({
      time: (T0 + min * 60) * 1000,
      tripId: `t${i}`,
      headsign: `To ${i}`,
      towards: `To ${i}`,
      live: true,
      cancelled: false,
      label: null,
      plannedLabel: null,
      shown: { category: 'S', number: '3' },
    }) as unknown as BoardDeparture;
const board = (...minutes: number[]): NearbyBoard => ({ departures: minutes.map((m, i) => dep(i, m)), at: T0 });
test('nearby boards retain the same 48 departures and half-minute grace as mobile', () => {
  const stop = { id: 'a', name: 'Bern', ll: [7.44, 46.95] as LngLat };
  const sample = board(...Array.from({ length: 52 }, (_, i) => 50 - i), -0.5);
  const from = (now: number) => boardsToKeep([stop], () => sample, now).stops[0].departures;
  const kept = from(T0);
  eq(kept.length, 48);
  eq(kept[0].time, (T0 - 30) * 1000);
  eq(kept[47].time, (T0 + 46 * 60) * 1000);
  eq(from(T0 + 0.001)[0].time, T0 * 1000);
  assert(kept.every((row) => !row.live));
  assert(sample.departures.every((row) => row.live));
});
const onBoard = (b: NearbyBoard | null, after = 0, failed = false) => {
  const s = boardShown(b, failed, T0 + after);
  return s.is === 'departures'
    ? s.list.map((d) => d.headsign).join(', ') + (s.asOf == null ? '' : ' as of then')
    : s.is;
};
test('a departure goes half a minute after it has left; an old board says so', () => {
  const b = board(0.5, 1, 2, 3, 4, 5),
    c = board(10, 20);
  deepEq(
    [0, 59, 60.5].map((s) => onBoard(b, s)),
    ['To 0, To 1, To 2, To 3', 'To 0, To 1, To 2, To 3', 'To 1, To 2, To 3, To 4 as of then'],
  );
  deepEq(
    [onBoard(c, 45), onBoard(c, 180), onBoard(c, -180), onBoard(c, 5, true)],
    ['To 0, To 1', 'To 0, To 1 as of then', 'To 0, To 1 as of then', 'To 0, To 1 as of then'],
  );
  deepEq(
    [onBoard(null), onBoard(null, 0, true), onBoard(board()), onBoard(board(1), 600), onBoard(board(1), 600, true)],
    ['loading', 'unavailable', 'none', 'loading', 'unavailable'],
  );
  eq(boardNext(board(1, 2), T0 + 95).length, 1);
});
test('the boards of the last visit: with their time, never as live, at most 12 hours, and only what is still to come', () => {
  const stops = [
      { id: 'a', name: 'Bern', ll: [7.44, 46.95] as LngLat },
      { id: 'b', name: 'Wankdorf', ll: [7.46, 46.96] as LngLat },
      { id: 'c', name: 'Not asked yet', ll: [7.47, 46.96] as LngLat },
    ],
    boards: Record<string, NearbyBoard> = { a: board(-1, 5, 700), b: board(-1) },
    dated = (b: NearbyBoard) => ({
      ...b,
      departures: b.departures.map((d) => ({
        ...d,
        serviceDate: '2026-01-01',
        seq: 1,
        shown: { ...d.shown, name: 'S3' },
      })),
    });
  const kept = boardsToKeep(stops, (id) => boards[id] && dated(boards[id]), T0),
    back = cleanBoards(JSON.parse(JSON.stringify(kept)))!;
  deepEq(
    back.stops.map((s) => [s.name, s.departures.map((d) => [d.headsign, d.live])]),
    [
      [
        'Bern',
        [
          ['To 1', false],
          ['To 2', false],
        ],
      ],
    ],
  );
  const shown: NearbyBoard = { departures: back.stops[0].departures, at: back.stops[0].at, isKept: true };
  eq(onBoard(shown, 1), 'To 1, To 2 as of then');
  deepEq(
    boardsToKeep(stops.slice(0, 1), () => shown, T0 + 200).stops.map((s) => s.at),
    [T0],
    'an old one is kept with its own time',
  );
  deepEq(
    [60, 11 * 3600, 12 * 3600 + 1, -13 * 3600].map((s) => boardsStillGood(back, T0 + s).length),
    [1, 1, 0, 0],
  );
  deepEq([cleanBoards(null), cleanBoards({ stops: [{ id: 'a' }, null] })?.stops], [undefined, []]);
});
useBackend(memStorage());
const HELD_STOPS = [
    { id: 'a', name: 'Bern', ll: [7.44, 46.95] as LngLat },
    { id: 'b', name: 'Wankdorf', ll: [7.46, 46.96] as LngLat },
  ],
  readAt = (s: number, ...mins: number[]): NearbyBoard => {
    const b = board(...mins);
    return {
      at: T0 + s,
      departures: b.departures.map((d) => ({
        ...d,
        serviceDate: '2026-01-01',
        seq: 1,
        shown: { ...d.shown, name: 'S3' },
      })),
    };
  },
  keptTimes = () => BOARDS_KEY.get().stops.map((s) => [s.id, s.at - T0]);
test('a refresh that fails, wholly or for one stop: each board keeps the time it was read at, and none is lost', () => {
  BOARDS_KEY.remove();
  let now = T0;
  const visit = () => boardsHeld({ isOn: () => true, now: () => now }),
    first = visit();
  for (const { id } of HELD_STOPS) first.put(id, readAt(0, 30, 60), first.era());
  first.save(HELD_STOPS);
  now = T0 + 1200;
  first.save(HELD_STOPS); // (none answered)
  deepEq(keptTimes(), [
    ['a', 0],
    ['b', 0],
  ]);
  first.put('b', readAt(1200, 40), first.era());
  first.save(HELD_STOPS); // (one did)
  deepEq(keptTimes(), [
    ['a', 0],
    ['b', 1200],
  ]);
  now = T0 + 1500;
  const next = visit();
  deepEq(
    next.last().map((s) => [s.id, s.at - T0]),
    [
      ['a', 0],
      ['b', 1200],
    ],
  );
  next.save(HELD_STOPS); // (the next visit, without a network)
  deepEq(keptTimes(), [
    ['a', 0],
    ['b', 1200],
  ]);
  eq(boardShown(next.of('a'), true, now).is === 'departures' && next.of('a')!.at, T0);
  next.save([{ id: 'new', name: 'Thun', ll: [7.63, 46.75] }]);
  deepEq(
    keptTimes(),
    [
      ['a', 0],
      ['b', 1200],
    ],
    'nothing read: those of before stay',
  );
});
test('kept departures that have all left say nothing any more: their stops go, and are not waited for', () => {
  BOARDS_KEY.remove();
  let now = T0;
  const held = boardsHeld({ isOn: () => true, now: () => now });
  held.put('a', readAt(0, 5), held.era());
  held.put('b', readAt(0, 20), held.era());
  held.save(HELD_STOPS);
  const back = boardsHeld({ isOn: () => true, now: () => now }),
    stops = back.last(),
    ids = () =>
      back
        .telling(stops)
        .map((s) => s.id)
        .join();
  eq(ids(), 'a,b');
  now = T0 + 5 * 60 + 31;
  eq(ids(), 'b');
  now = T0 + 20 * 60 + 31;
  eq(ids(), '');
  deepEq(back.last(), []);
});
test('clearing the history clears the boards too, and what was asked before is not kept afterwards', () => {
  BOARDS_KEY.remove();
  const held = boardsHeld({ isOn: () => true, now: () => T0 }),
    asked = held.era();
  held.put('a', readAt(0, 30), asked);
  held.save(HELD_STOPS);
  held.forget();
  deepEq(keptTimes(), []);
  held.put('b', readAt(0, 30), asked); // (its answer comes only now)
  held.save(HELD_STOPS);
  deepEq(keptTimes(), []);
  assert(!!held.of('b'), 'but it is shown');
  held.put('b', readAt(1, 30), held.era());
  held.save(HELD_STOPS);
  deepEq(keptTimes(), [['b', 1]]);
  let switched: (patch: { searchHistory?: boolean }) => void = () => {};
  nowForget.start({ onChange: (then) => (switched = then) }); // (as the app does in either look)
  SEARCH_HISTORY.clear();
  deepEq(keptTimes(), []);
  held.save(HELD_STOPS);
  deepEq(keptTimes(), [['b', 1]]);
  switched({ searchHistory: false });
  deepEq(keptTimes(), []);
});
test('drawn again just after the minute, or when something goes', () => {
  const ticks = (from: number, goes: number[] = []) => {
    const out = [from];
    while (out.length < 4) out.push(Math.round(nextTick(out.at(-1)!, goes) * 100) / 100);
    return out;
  };
  deepEq(ticks(6010), [6010, 6060.05, 6120.05, 6180.05]);
  deepEq(ticks(6060), [6060, 6060.05, 6120.05, 6180.05]);
  deepEq(ticks(6010, [5990, 6030, 6030, 6150]), [6010, 6030.05, 6060.05, 6120.05]);
});
test('the last way home: when to leave by, soon how long, then that it is time, and gone', () => {
  const leave = 60 * 1000,
    ride = leave + 300;
  deepEq(
    [leave - 7200, leave - 1800, leave - 1799, leave, ride - 1, ride].map((t) => lastWaySays(leave, ride, t)),
    [
      { says: 'by', t: leave },
      { says: 'in', min: 30 },
      { says: 'in', min: 29 },
      { says: 'now' },
      { says: 'now' },
      { says: 'left', t: ride },
    ],
  );
});

group('A journey as a card takes it');
await testAsync('when to leave, with what and from where; none that cannot be made', async () => {
  const call = (name: string, dep: number, aimed = dep, label = '', plannedLabel?: string) => ({
    dep,
    aimedDep: aimed,
    arr: dep,
    aimedArr: dep,
    quay: { stationName: name, label },
    plannedLabel,
  });
  const ride = (from: ReturnType<typeof call>) => ({
    type: 'ride',
    from,
    line: { category: 'B', number: '107', operator: 'x', to: 'Y', name: 'Bus 107' },
    legs: [{}],
    live: [{}],
  });
  let steps: Record<string, unknown>[] = [],
    level = 'ok',
    trouble: string | null = null,
    going = true;
  await withMocks(
    [
      ['engine-journey.ts', { runs: () => going }, SRC_URL],
      ['ride-trouble.ts', { rideTrouble: () => trouble }],
      [
        'journey-steps.ts',
        {
          buildSteps: () => steps,
          isRide: (p: { type: string }) => p.type === 'ride',
          startOf: (s: { t0?: number }[], j: { t0: number }) => s[0]?.t0 ?? j.t0,
          endOf: (_: unknown, j: { t1: number }) => j.t1,
          lineLabel: () => '',
          liveMs: () => null,
          stopName: () => '',
          spareOf: () => ({ level }),
          lateMin: (c: { dep: number; aimedDep: number }) => Math.round((c.dep - c.aimedDep) / 60),
        },
      ],
    ],
    async () => {
      const { optionOf } = (await import(`${new URL('../src/shell/now-option.ts', import.meta.url).href}`)) as {
        optionOf(j: unknown): NowOption | null;
      };
      const parts = [{ type: 'walk' }, ride(call('A', 600, 420, 'U', 'T')), ride(call('B', 900))],
        j = (await sayer())({ t0: 600_000, t1: 1_900_000, parts }, { lateMin: 3 }, [{ board: { movedFrom: 'T' } }]);
      steps = [{ type: 'walk', t0: 300_000 }, { type: 'ride' }, { type: 'change' }, { type: 'ride' }];
      deepEq(optionOf(j), {
        leave: 300,
        arrive: 1900,
        line: { category: 'B', number: '107', operator: 'x', to: 'Y' },
        quay: { label: 'U', planned: 'T' },
        late: 3,
        changes: 1,
      });
      const early = (await sayer())({ t0: 600_000, t1: 1_900_000, parts }, { lateMin: -2 }, [{}]);
      eq(optionOf(early)?.late, -2, 'early first ride stays negative');
      level = 'tight';
      assert(!!optionOf(j), 'a tight one is one');
      level = 'missed';
      eq(optionOf(j), null, 'too late for the second');
      [level, trouble] = ['ok', 'cancelled'];
      eq(optionOf(j), null);
      [trouble, going] = [null, false];
      eq(optionOf(j), null);
      going = true;
      deepEq(optionOf({ ...j, parts: [{ type: 'walk' }] }), { leave: 300, arrive: 1900, late: 0, changes: 0 });
    },
  );
});

group("The page's own files");
test("now.css: every rule only with the switch, and its colours are the frame's", () => {
  const css = fs.readFileSync(path.join(ROOT, 'apps/web/styles/now.css'), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '');
  const rules = [...css.matchAll(/([^{};]+)\{[^{}]*\}/g)]
    .map((m) => m[1].trim())
    .filter((s) => !/^(from|to|@)/.test(s));
  assert(rules.length > 0, 'no selectors found');
  for (const r of rules)
    for (const part of r.split(/,(?![^(]*\))/)) assert(part.trim().startsWith(':root[data-look]'), part);
  deepEq(
    [
      ...new Set(
        css
          .match(/#[0-9a-f]{3,8}\b/gi)!
          .map((c) => c.toUpperCase())
          .filter((c) => c !== '#000'),
      ),
    ].sort(),
    ['#D70015', '#FFFFFF'],
    "the bin's red and what stands on it are the same in light and dark",
  );
});
test('its words are in all three languages', () => {
  const words = [
    'Pin',
    'Unpin',
    'Pinned',
    'Set off',
    'not',
    '{1} change',
    '{1} changes',
    'As of {1}',
    'No internet · as of {1}',
    'Not updated · as of {1}',
    'No internet connection',
    'No location found',
    'Your location is only approximate',
    'Show what leaves near you',
    'Your location shows the stops around you and starts journeys there.',
    'Choose where from',
    'Search for a stop or a place instead.',
    'Add Home and Work',
    'Don’t show this again',
    'No stops near you',
    'No connection',
    'removed',
    'is no longer pinned',
    'Leave in {1} min',
    'Time to leave',
    'Last way home',
    'From here',
    'Departures as of {1}',
    'No connection · departures as of {1}',
  ];
  for (const l of ['de', 'fr', 'it']) {
    const all = JSON.parse(fs.readFileSync(path.join(ROOT, `shared/i18n/${l}.json`), 'utf8')) as Record<string, string>;
    deepEq(
      words.filter((w) => !all[w]),
      [],
      l,
    );
  }
});
finish('look_now');
