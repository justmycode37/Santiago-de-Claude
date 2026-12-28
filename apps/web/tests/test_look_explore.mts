// "Good for today" of the new look's page Explore: what is suggested, when and to whom, as in the iPhone app (its ExploreTests.swift, case by case); the words, the lists,
// the photos and the shade under white words on them.
//   node apps/web/tests/test_look_explore.mts
import fs from 'node:fs';
import path from 'node:path';
import {
  FILES,
  NO_DATA,
  ends,
  hikeTitle,
  invitation,
  readData,
  type Area,
  type Data,
  type Hike,
  type Trip,
} from '../src/explore/data.ts';
import { daylight } from '../src/explore/daylight.ts';
import { find, LISTS, type List } from '../src/explore/find.ts';
import {
  commonsAt,
  credits,
  isExample,
  ofKind,
  ofPlace,
  ofTile,
  pageOf,
  picks,
  picturedTrips,
  pickRow,
  seasonOf,
  sourcesOf,
  underSidebar,
  type Photo,
  type Photos,
  type Shelf,
} from '../src/explore/photos.ts';
import {
  askTravel,
  choose,
  directions,
  isGone,
  keyOf,
  KINDS,
  MOST,
  NOW,
  question,
  sortOf,
  takes,
  walkAt,
  whenFor,
  withoutTime,
  type Happening,
  type Kind,
  type Plan,
  type Question,
  type Suggestion,
  type Takes,
  type Travel,
  type When,
  type Why,
} from '../src/explore/rules.ts';
import { contrast, crop, hueOf, luminance, pixelsIn, shadeFor, times, WORDS, type Rgb } from '../src/explore/shade.ts';
import {
  coverOf,
  ExploreStore,
  inPlace,
  MOST_ASKS,
  weekend,
  type Ask,
  type Circumstances,
} from '../src/explore/store.ts';
import { askVisit } from '../src/explore/visit.ts';
import {
  away,
  dayWord,
  facts,
  isOver,
  kicker,
  lineOf,
  nameOf,
  noteOf,
  plainText,
  promise,
  snowNote,
  stretch,
  way,
} from '../src/explore/words.ts';
import { fromSwiss, swissHm, swissParts } from '../src/swiss-time.ts';
import { ROOT, assert, deepEq, eq, finish, group, near, test, testAsync } from './test-util.mts';
const at = (s: string) => fromSwiss(s.slice(0, 10), s.slice(11)),
  MIN = 60_000,
  HOUR = 60 * MIN,
  DAY = 24 * HOUR;
const bern: LngLat = [7.4391, 46.9489],
  winter = at('2027-01-14T09:00') /* a Thursday */,
  summer = at('2027-07-15T09:00');
/** A point so many kilometres north of Bern. */
const north = (km: number): LngLat => [bern[0], bern[1] + km / 111.195];
const area = (id: string, lifts: number, km: number, slopes = 50): Area => ({
    id,
    name: id,
    lifts,
    km: slopes,
    door: north(km),
    plain: id.toLowerCase(),
    towns: [],
  }),
  noStop = (a: Area): Area => ({ ...a, door: null });
const hike = (id: string, km: number, o: Partial<Hike> = {}): Hike => ({
  id,
  name: `Way ${id}`,
  from: `A${id}`,
  to: 'B',
  km: 8,
  up: 100,
  minutes: 120,
  top: 700,
  level: 0,
  isFree: false,
  hasStops: true,
  start: north(km),
  isWhole: false,
  ...o,
});
const trip = (id: string, km: number, hours = 'Tu-Su 10:00-17:00', o: Partial<Trip> = {}): Trip => ({
  id,
  kind: 'museum',
  name: id,
  town: '',
  hours,
  website: '',
  wheelchair: '',
  at: north(km),
  isOutside: false,
  isOpenAir: false,
  top: 0,
  ...o,
});
const sight = (id: string, kind: string, km: number, top = 0) => trip(id, km, '', { kind, isOutside: true, top });
const event = (
  id: string,
  day: string,
  from: string,
  to: string,
  km: number,
  o: Partial<Happening> = {},
): Happening => ({
  id,
  title: id,
  at: north(km),
  venue: 'Hall, Street 1',
  tags: [],
  start: at(`${day}T${from}`),
  end: at(`${day}T${to}`),
  areaOnly: false,
  ...o,
});
const data = (d: Partial<Data>): Data => ({ ...NO_DATA, ...d }),
  list = <T,>(n: number, make: (i: number) => T) => Array.from({ length: n }, (_, i) => make(i));
const ask = (now: number, d: Partial<Data>, o: Partial<Question> = {}) =>
    question({ now, here: bern, data: data(d), ...o }),
  ids = (q: Question) => choose(q).map((s) => s.id);
const sorted = (l: Iterable<string>) => [...l].sort(),
  same = (a: Iterable<string>, b: Iterable<string>, msg?: string) => deepEq(sorted(a), sorted(b), msg),
  said = (s: Suggestion, now: number) => plainText(facts(s, now));
const took = (minutes: number, arrival: number, by: Takes['by'] = 'train', leave: number | null = null): Takes => ({
  minutes,
  arrival,
  by,
  leave,
});

group('The mix');
test('one of each kind, the nearest, and a second one only where another kind has nothing', () => {
  const d = {
    ski: [area('big', 24, 50), area('other', 20, 60), area('third', 20, 61)],
    hikes: list(4, (i) => hike(`${i + 1}.01`, (i + 1) * 3)),
    trips: list(4, (i) => trip(`t${i}`, 11 + i)),
  };
  const events = list(4, (i) => event(`e${i + 1}`, '2027-01-14', '14:00', '16:00', i + 1)),
    kinds = (q: Question, n?: number) => choose(q, n).map((s) => s.kind);
  deepEq(kinds(ask(winter, d, { events })), ['ski', 'event', 'hike', 'trip']);
  eq(choose(ask(winter, d, { events }))[1].id, 'event:e1');
  deepEq(kinds(ask(winter, { ...d, trips: [] }, { events })), ['ski', 'event', 'hike', 'ski']);
  deepEq(
    kinds(ask(winter, d, { events, last: new Set<Kind>(['ski', 'event']) }), 2),
    ['hike', 'trip'],
    'Sunday: other kinds than Saturday',
  );
});
test('only what is on, and not what is left out', () => {
  const d = { ski: [area('a', 24, 50)], hikes: [hike('1.01', 5)] };
  deepEq(ids(ask(winter, d)), ['ski:a', 'hike:1.01']);
  deepEq(ids(ask(winter, d, { kinds: new Set(['hike']) })), ['hike:1.01']);
  deepEq(ids(ask(winter, d, { kinds: new Set(['hike']), without: new Set(['hike:1.01']) })), []);
});
test('the same all day, others the next; one shown stays when others come nearer', () => {
  const d = { trips: list(30, (i) => trip(`t${i}`, 10 + i, 'Mo-Su 08:00-20:00')) },
    first = ids(ask(at('2027-01-14T08:00'), d));
  deepEq(ids(ask(at('2027-01-14T13:00'), d)), first);
  assert(new Set(list(10, (i) => ids(ask(at(`2027-01-${15 + i}T08:00`), d)).join())).size > 5);
  same(ids(ask(at('2027-01-14T13:00'), d, { here: north(50), kept: first })), first);
});

group('Is it true now');
test('events: today, near, not nearly over; many before few; a series and a door once', () => {
  const on = (now: number, events: Happening[], tags: string[] = []) =>
      ids(ask(now, {}, { events, tags: new Set(tags) })),
    day = '2027-01-14';
  const all = [
    event('later', day, '14:00', '16:00', 1),
    event('over', day, '07:00', '08:00', 1.1),
    event('tomorrow', '2027-01-15', '14:00', '16:00', 1.2),
    event('weekly', day, '14:00', '16:00', 1.3, { start: null, end: null }),
    event('far', day, '14:00', '16:00', 60),
    event('on', day, '08:00', '12:00', 1.4),
    event('somewhere', day, '14:00', '16:00', 0.5, { areaOnly: true }),
  ];
  deepEq(on(winter, all), ['event:on', 'event:later'], 'the one that is on first');
  deepEq(on(at('2027-01-14T11:30'), all), ['event:later'], 'half an hour is too little');
  deepEq(on(at('2027-01-14T15:30'), all), []);
  const mixed = [
    event('wool', day, '14:00', '16:00', 1),
    event('group', day, '14:00', '16:00', 0.5, { tags: ['women'] }),
    event('market', day, '10:00', '18:00', 15, { title: 'Berner Wochenmarkt' }),
  ];
  deepEq(on(winter, mixed), ['event:market', 'event:wool', 'event:group']);
  eq(on(winter, mixed, ['women'])[0], 'event:group', 'chosen in the settings');
  deepEq(
    on(winter, [
      event('a', day, '14:00', '16:00', 1, { title: 'Café' }),
      event('b', day, '17:00', '18:00', 2, { title: 'Café' }),
      event('c', day, '18:00', '19:00', 1),
    ]),
    ['event:a'],
  );
});
test('skiing: worth the way, in the season, while the lifts run', () => {
  const ski = [area('large', 24, 60), area('small', 2, 60), area('one', 1, 5), noStop(area('nostop', 30, 90))];
  deepEq(ids(ask(winter, { ski })), ['ski:large']);
  deepEq(ids(ask(summer, { ski })), []);
  deepEq(ids(ask(at('2027-01-14T14:00'), { ski })), [], 'the lifts stop soon after');
  deepEq(ids(ask(at('2027-01-14T06:00'), { ski })), ['ski:large']);
  deepEq(ids(ask(winter, { ski }, { openLifts: new Map([['large', 0]]) })), [], 'closed');
  deepEq(choose(ask(winter, { ski }, { openLifts: new Map([['large', 13]]) }))[0].why, {
    is: 'lifts',
    open: 13,
    all: 24,
  });
});
test('biking in summer, by light', () => {
  const mtb = [area('trails', 3, 40, 80), area('few', 0, 3, 4)];
  deepEq(ids(ask(summer, { mtb })), ['bike:trails']);
  deepEq([ids(ask(winter, { mtb })), ids(ask(at('2027-07-15T19:30'), { mtb }))], [[], []]);
});
test('hikes: no snow, light enough, not longer there than on it, a way back, a route once', () => {
  const only = (h: Hike, now: number) => ids(ask(now, { hikes: [h] })).length > 0,
    h = (o: Partial<Hike> = {}, km = 5) => hike('1.01', km, o);
  deepEq(
    [only(h(), winter), only(h({ top: 1800 }), winter), only(h({ top: 1800 }), summer)],
    [true, false, true],
    'snow',
  );
  deepEq(
    [only(h({ minutes: 270 }), at('2027-01-14T13:00')), only(h({ minutes: 270 }), at('2027-07-15T13:00'))],
    [false, true],
    'dark on the way',
  );
  deepEq(
    [
      only(h({ minutes: 60 }, 60), winter),
      only(h({ minutes: 420 }), summer),
      only(h({ level: 2 }), summer),
      only(h({ hasStops: false }), summer),
    ],
    [false, false, false, false],
  );
  eq(ids(ask(winter, { hikes: [hike('38.01', 5), hike('38.02', 6)] })).length, 1, 'two stages of one route');
  eq(
    ids(
      ask(winter, {
        hikes: [
          hike('1.01', 5, { from: 'Lugano', to: 'Morcote' }),
          hike('2.01', 5.1, { from: 'Morcote', to: 'Lugano' }),
        ],
      }),
    ).length,
    1,
    'two between the same places',
  );
});
test('visits by the opening hours', () => {
  const only = (hours: string, now: number, km = 20) => choose(ask(now, { trips: [trip('t', km, hours)] }))[0]?.why,
    visit = (o: object) => ({ is: 'visit', kind: 'museum', ...o });
  const tenToFive = 'Tu-Su 10:00-17:00',
    check = { is: 'check', kind: 'museum' };
  deepEq(only(tenToFive, at('2027-01-14T11:00')), visit({ until: '17:00' }));
  deepEq(only(tenToFive, at('2027-01-14T08:00')), visit({ from: '10:00', until: '17:00' }));
  deepEq(only('24/7', at('2027-01-14T08:00')), visit({}));
  deepEq(only('Apr-Oct: 10:00-18:00; Nov-Mar: 10:00-16:00', winter), visit({ from: '10:00', until: '16:00' }));
  deepEq(only('Mo-Su 10:00-17:00', at('2026-12-25T11:00')), check, 'a public holiday it says nothing about');
  deepEq(only('Mo-Su 10:00-sunset', winter), check);
  for (const [hours, now, km, why] of [
    [tenToFive, '2027-01-14T15:45', 20, 'shut soon after one is there'],
    [tenToFive, '2027-01-11T11:00', 20, 'a Monday'],
    ['Th 16:00-20:00', '2027-01-14T08:00', 20, 'hours at the door'],
    ['Apr-Oct: Mo-Su 10:00-17:00', '2027-01-14T09:00', 20, 'out of its season'],
    [tenToFive, '2027-03-29T11:00', 20, 'Easter Monday: shut on Mondays anyway'],
    ['Mo-Su 10:00-sunset', '2027-01-14T16:00', 20, 'too late to go and see'],
    [tenToFive, '2027-01-14T11:00', 3, 'around the corner is no trip'],
  ] as const)
    eq(only(hours, at(now), km), undefined, why);
});
test('26 December is a holiday in some cantons, and on Christmas Eve many places are shut', () => {
  const day = at('2026-12-26T11:00'),
    eve = at('2026-12-24T11:00');
  deepEq(
    ['Mo-Su 10:00-17:00', 'Mo-Su,PH 10:00-17:00', 'Mo-Su 10:00-17:00; PH off', '24/7'].map((h) => askVisit(h, day)),
    ['unknown', { until: '17:00' }, 'unknown', {}],
  );
  deepEq(
    [askVisit('Mo-Su 10:00-17:00', at('2026-12-26T09:00')), askVisit('Mo-Su 10:00-17:00', at('2026-12-27T11:00'))],
    ['unknown', { until: '17:00' }],
  );
  deepEq(
    [
      'Tu-Su 10:00-17:00',
      'Tu-Su 10:00-17:00; PH off',
      'Fr-Su 10:00-17:00',
      'Tu-Su,PH 10:00-17:00; Dec 24 off',
      'Tu-Su,PH 10:00-17:00',
      'Tu-Su 10:00-17:00; Dec 24 10:00-14:00',
      '24/7',
    ].map((h) => askVisit(h, eve)),
    ['unknown', 'unknown', 'closed', 'closed', { until: '17:00' }, { until: '14:00' }, {}],
  );
});
test('sights in the open are there by day, and never said to be open', () => {
  const only = (t: Trip, now: number) => choose(ask(now, { trips: [t] }))[0],
    town = sight('Murten', 'town', 20),
    top = sight('top', 'viewpoint', 12, 1885);
  deepEq(only(town, winter).why, { is: 'sight', kind: 'town' });
  deepEq(
    [
      only(town, at('2027-01-14T16:30')),
      only(sight('here', 'town', 0.1), winter),
      only(sight('bridge', 'bridge', 25), winter),
      only(top, winter),
    ].map(Boolean),
    [false, false, false, false],
  );
  deepEq(
    [only(town, at('2027-07-15T19:00')), only(sight('bridge', 'bridge', 2), winter), only(top, summer)].map(Boolean),
    [true, true, true],
  );
  const early = at('2027-07-15T06:30'),
    saturday = at('2027-01-16T08:00');
  deepEq(whenFor(only(sight('near', 'town', 5), early), null, early), { arrive: true, at: at('2027-07-15T09:00') });
  deepEq(
    whenFor(only(town, early), null, early),
    { arrive: false, at: at('2027-07-15T08:00') },
    'not off at seven for what is far',
  );
  deepEq(whenFor(only(town, saturday), saturday, winter), { arrive: false, at: saturday });
  assert(!said(only(town, winter), winter).includes('open'));
});
test('what has hours but lies in the open: nobody goes there in the dark', () => {
  const why = (hours: string, now: number, isOpenAir = true): Why | undefined =>
      choose(ask(now, { trips: [trip('a', 20, hours, { isOpenAir })] }))[0]?.why,
    until = (w?: Why) => (w?.is === 'visit' ? w.until : undefined);
  const dusk = swissHm(daylight(winter, north(20))!.set),
    long = 'Mo-Su 08:00-20:00',
    late = at('2027-01-14T16:15');
  deepEq(
    [
      why(long, winter),
      why('Mo-Su 08:00-02:00', winter),
      why(long, winter, false),
      why('Mo-Su 08:00-16:00', winter),
      why(long, summer),
    ].map(until),
    [dusk, dusk, '20:00', '16:00', '20:00'],
  );
  deepEq([why(long, late), why(long, late, false)].map(Boolean), [false, true]);
  deepEq(
    [why('24/7', winter), why('', winter), why('24/7', at('2027-01-14T20:00'))],
    [{ is: 'sight', kind: 'museum' }, { is: 'sight', kind: 'museum' }, undefined],
    'nobody shuts it',
  );
});
test('places of several sorts first, those to look up last, one of two beside each other', () => {
  const castle = trip('castle', 15, 'Mo-Su 10:00-17:00', { kind: 'castle' }),
    museums = list(6, (i) => trip(`m${i}`, 10 + i, 'Mo-Su 10:00-17:00')),
    kinds = new Set<Kind>(['trip']);
  for (let day = 11; day <= 24; day++) {
    const l = ids(ask(at(`2027-01-${day}T09:00`), { trips: [...museums, castle] }, { kinds }));
    assert(l.length === 4 && l.slice(0, 2).includes('trip:castle'), `${day}: ${l}`);
  }
  const trips = [
    ...museums,
    sight('town', 'town', 12.5),
    sight('fountain', 'fountain', 1),
    sight('park', 'park', 1.2),
    trip('castle', 9, '10:00-sunset', { kind: 'castle' }),
  ];
  for (let day = 12; day <= 22; day++) {
    const l = choose(ask(at(`2027-01-${day}T09:00`), { trips }, { kinds }));
    eq(new Set(l.map((s) => sortOf(trips.find((t) => t.id === keyOf(s))!))).size, 4, `${day}`);
    deepEq(l.at(-1)!.why, { is: 'check', kind: 'castle' });
  }
  eq(
    ids(
      ask(at('2027-01-14T11:00'), {
        trips: [trip('pit', 12, '24/7'), sight('park', 'town', 12.1), sight('town', 'town', 14)],
      }),
    ).length,
    2,
  );
});
test('free of barriers: no skiing, signed ways, places that say so', () => {
  const d = {
    ski: [area('a', 24, 50)],
    hikes: [hike('1.01', 5), hike('145.00', 6, { minutes: 85, level: 1, isFree: true })],
    trips: [
      trip('no', 10),
      trip('yes', 12, undefined, { wheelchair: 'yes' }),
      trip('limited', 13, undefined, { wheelchair: 'limited' }),
    ],
  };
  deepEq(ids(ask(winter, d, { isFree: true })), ['hike:145.00', 'trip:yes']);
  assert(!ids(ask(winter, d)).includes('hike:145.00'));
});
test('daylight, to four minutes', () => {
  for (const [day, rise, set] of [
    ['2027-01-14', '08:11', '17:06'],
    ['2027-06-21', '05:33', '21:29'],
    ['2027-03-20', '06:33', '18:42'],
  ]) {
    const l = daylight(at(`${day}T09:00`), bern)!;
    near(l.rise, at(`${day}T${rise}`), 4 * MIN, day);
    near(l.set, at(`${day}T${set}`), 4 * MIN, day);
  }
  eq(daylight(winter, [20, 78]), null);
});

group('How long it takes');
test('what the engine says changes the choice', () => {
  const ski = [area('a', 24, 50), area('b', 20, 52), area('c', 20, 54)],
    by = (t: [string, Travel][]) => choose(ask(winter, { ski }, { travel: new Map(t) }));
  deepEq(
    by([]).map((s) => s.id),
    ['ski:a', 'ski:b', 'ski:c'],
  );
  deepEq(
    by([
      ['ski:a', 'none'],
      ['ski:b', took(200, winter + 200 * MIN)],
    ]).map((s) => s.id),
    ['ski:c'],
    'no way there, and too long a way',
  );
  assert(
    !by([['ski:a', took(80, at('2027-01-14T15:00'))]]).some((s) => s.id === 'ski:a'),
    'the next train is too late',
  );
  eq(takes(by([['ski:a', took(80, at('2027-01-14T10:30'))]])[0].travel)?.minutes, 80);
});
await testAsync('a way is one that can still be gone', async () => {
  const now = winter,
    opens: When = { arrive: true, at: now + HOUR },
    plan = (minutes: number, dep: number, o: Partial<Plan> = {}): Plan => ({
      minutes,
      departure: now + dep * MIN,
      arrival: now + (dep + minutes) * MIN,
      by: 'train',
      runs: true,
      ...o,
    });
  let asked: When[] = [];
  const get = (q: When, ...plans: (Plan | null)[]) => (
    (asked = []), askTravel(q, now, async (w) => (asked.push(w), plans[Math.min(asked.length, plans.length) - 1]))
  );
  const ok = plan(33, 7),
    gone = plan(65, -5),
    walk = plan(20, 0, { by: null });
  deepEq(await get(NOW, ok), took(33, now + 40 * MIN, 'train', now + 7 * MIN));
  deepEq([await get(NOW, plan(33, 7, { runs: false })), await get(NOW, null)], ['none', 'none']);
  eq(takes(await get(opens, gone, ok))?.minutes, 33);
  deepEq(asked, [opens, NOW], 'the one that is there as it opens has left: the next one');
  eq(await get(opens, gone, gone), 'none');
  deepEq(await get(opens, walk), took(20, walk.arrival, null, now + 40 * MIN), 'on foot one sets out in time for it');
  deepEq(await get({ arrive: true, at: now + 10 * MIN }, walk), took(20, walk.arrival, null, null), 'or now');
  eq(walkAt(10, { arrive: false, at: at('2027-01-14T08:00') }), at('2027-01-14T08:00'), 'not before the day begins');
});

group('The page over a day');
const three = data({ ski: [area('a', 24, 50), area('b', 20, 52), area('c', 20, 54)], trips: [trip('t', 12)] });
/** Enough for four days. */
const plenty = data({
  ski: [...three.ski, ...list(4, (i) => area(`s${i}`, 24, 56 + i))],
  trips: [...three.trips, ...list(8, (i) => trip(`t${i}`, 14 + i, 'Mo-Su 10:00-17:00'))],
});
const like = (o: Partial<Circumstances> = {}): Circumstances => ({
  here: bern,
  isPosition: true,
  kinds: new Set(['ski', 'trip']),
  isFree: false,
  tags: new Set(),
  events: [],
  options: '',
  pictured: null,
  ...o,
});
const evening = (events: Happening[] = []) => like({ kinds: new Set(['ski', 'trip', 'event']), events }),
  pictured = (these: string[]) =>
    like({ kinds: new Set(['trip']), pictured: () => new Set(these.map((k) => 'trip:' + k)) });
const sunday = at('2027-01-17T09:00'),
  down = () => {
    throw new Error('down');
  },
  all = (s: ExploreStore) => [...s.cover, ...s.more, ...s.later],
  names = (l: Suggestion[]) => l.map((s) => s.id),
  keys = (l: Suggestion[]) => l.map(keyOf);
/** 40 minutes, whenever. */
const train = (q: When, now: number): Takes =>
    ((there) => took(40, there, 'train', there - 40 * MIN))(q.arrive ? q.at! : (q.at ?? now) + 40 * MIN),
  days = (l: Suggestion[]) => l.map((s) => (s.day === undefined ? null : swissParts(s.day).day));
const until = async (is: () => boolean) => {
  for (let i = 0; i < 2000 && !is(); i++) await new Promise((r) => setTimeout(r, 1));
  assert(is(), 'never came');
};
/** Nobody loses patience while this is there. */
const patient = (s: ExploreStore) => (
  (s.wait = (_, signal) => new Promise((done) => signal.addEventListener('abort', () => done(), { once: true }))), s
);
await testAsync('asks only for what is shown, and once; in another town anew', async () => {
  const store = new ExploreStore(three),
    asked: string[] = [],
    io = { ask: (async (s) => (asked.push(s.id), s.id === 'ski:a' ? 'none' : took(40, sunday + 40 * MIN))) as Ask };
  await store.update(like(), sunday, io);
  same(names(store.today), ['trip:t', 'ski:b', 'ski:c'], 'a has no way there: the next one');
  same(asked, ['ski:a', 'ski:b', 'ski:c', 'trip:t']);
  assert(store.today.every((s) => takes(s.travel)?.minutes === 40) && !store.isUnanswered);
  await store.update(like({ here: north(0.1) }), sunday + MIN, io);
  eq(asked.length, 4);
  await store.update(like({ here: north(6) }), sunday + 2 * MIN, io);
  assert(asked.length > 4);
});
await testAsync('nothing goes away under a finger, and offline all can be read', async () => {
  const store = patient(new ExploreStore(three)),
    rows: string[][] = [];
  store.onChange = () => {
    if (rows.at(-1)?.join() !== names(store.today).join()) rows.push(names(store.today));
  };
  await store.update(like(), sunday, {
    ask: async (s) => {
      assert(store.today.find((t) => t.id === s.id)?.isAsked, s.id);
      assert(
        store.today.every((t) => !t.travel || !t.isAsked),
        'what is answered can be read',
      );
      return s.id === 'ski:a' ? 'none' : took(40, sunday + 40 * MIN);
    },
  });
  assert(store.today.every((s) => !s.isAsked) && rows.length > 1);
  rows
    .slice(1)
    .forEach((b, i) =>
      rows[i].forEach((id, k) => assert(!b.includes(id) || b.indexOf(id) === k, JSON.stringify(rows))),
    );
  await store.update(like({ here: north(6) }), sunday + 2 * MIN, { ask: async () => down() });
  assert(store.today.length && [...store.today, ...store.later].every((s) => !s.isAsked));
});
await testAsync(
  'a card of the cover promises a journey: a quick answer waits for no slow one, and those without a way go',
  async () => {
    const store = new ExploreStore(three),
      covers: string[][] = [];
    let isOver = false;
    store.onChange = () => {
      if (covers.at(-1)?.join() !== names(store.cover).join()) covers.push(names(store.cover));
    };
    store.wait = async (_, signal) => {
      await until(() => signal.aborted || store.cover.find((s) => s.id === 'trip:t')?.isAsked === false);
      isOver = true;
    };
    await store.update(like(), sunday, {
      ask: async (s) => {
        if (s.id === 'ski:a' || s.id === 'ski:b') await until(() => isOver && !store.cover.some((c) => c.isAsked));
        return s.id === 'ski:a' ? 'none' : took(s.id === 'ski:b' ? 300 : 40, sunday + 40 * MIN);
      },
    });
    eq(covers[0].length, 3);
    assert(
      covers.some((c) => c.join() === 'trip:t'),
      JSON.stringify(covers),
    );
    deepEq(covers.at(-1), ['trip:t', 'ski:c'], 'another one comes, behind');
    same(names(store.today), names(store.cover));
  },
);
test('the cover and the rows keep their places', () => {
  const s = (id: string, minutes?: number, isAsked = false): Suggestion => ({
    id,
    kind: 'trip',
    name: id,
    why: { is: 'sight', kind: 'town' },
    at: bern,
    km: 1,
    travel: minutes === undefined ? null : took(minutes, winter),
    isAsked,
  });
  const cover = (l: Suggestion[], before: string[] = [], front: string | null = null, readable: string[] = []) =>
    names(coverOf(l, before, front, new Set(readable))).join('');
  eq(cover([s('a', undefined, true), s('b', 40), s('c')]), 'abc', 'still waiting');
  eq(cover([s('a'), s('b')]), 'ab', 'no network: how far away they are');
  eq(cover([s('a'), s('b', 40), s('c')]), 'b');
  eq(cover([s('a'), s('b', 40)], ['a', 'b']), 'b', 'what was grey till now, though it is in front');
  const read = ['a', 'b', 'c', 'd'];
  eq(cover([s('a'), s('b'), s('c'), s('d', 40)], read, 'b', read), 'abd', 'up to the one in front they stay');
  eq(cover([s('a'), s('c'), s('d', 40)], read, 'b', read), 'd', 'no way there: that one goes');
  eq(cover([s('a', 40), s('e', 40), s('c', 40), s('d', 40)], read, 'c', read), 'aecd');
  eq(cover([s('e', 40), s('d', 40), s('b', 40)], ['b'], null, ['b']), 'bed', 'new ones behind');
  const rows = (l: string, before: string) =>
    names(
      inPlace(
        [...l].map((c) => s(c)),
        [...before],
      ),
    ).join('');
  deepEq([rows('acde', 'abcd'), rows('ad', 'abcd'), rows('bac', ''), rows('', 'a')], ['aecd', 'ad', 'bac', '']);
});
await testAsync('a late answer leaves its row further down as it is, until one comes back to the page', async () => {
  const store = new ExploreStore(three),
    some = took(40, winter + 40 * MIN);
  let slow = '',
    wasGrey = false;
  store.wait = async (_, signal) => until(() => signal.aborted || wasGrey);
  await store.update(like(), winter, {
    ask: async (s, _, q) => {
      if (!slow && q.at !== null && q.at > winter + DAY) slow = s.id;
      if (s.id !== slow) return some;
      wasGrey ||= store.later.some((l) => l.isAsked);
      await until(() => !store.later.some((l) => l.isAsked));
      return 'none';
    },
  });
  assert(wasGrey);
  deepEq(
    store.later.filter((s) => s.id === slow).map((s) => s.travel),
    [null],
    'without a time',
  );
  await store.update(like(), winter + MIN, { ask: async (s) => (assert(s.id !== slow), some) });
  assert(store.later.some((s) => s.id === slow));
  store.leave();
  await patient(store).update(like(), winter + 2 * MIN, { ask: async (s) => (s.id === slow ? 'none' : some) });
  assert(!store.later.some((s) => s.id === slow));
});
await testAsync('closed lifts: another area, heard of late too, and asked sparingly', async () => {
  const io = (openLifts: (id: string) => Promise<number | null>) => ({
      openLifts,
      ask: (async (_, __, q) => train(q, winter)) as Ask,
    }),
    ski = like({ kinds: new Set(['ski']) });
  const late = new ExploreStore(three);
  late.patience = 20;
  await late.update(
    ski,
    winter,
    io(async () => (await until(() => !late.today.some((s) => s.isAsked)), 0)),
  );
  deepEq([names(late.today), names(late.cover)], [[], ['ski:a', 'ski:b', 'ski:c']], 'tomorrow’s');
  assert(
    late.cover.every((s) => s.day !== undefined && !noteOf(s)),
    'whether they run then nobody knows',
  );
  const store = new ExploreStore(three);
  await store.update(
    like(),
    winter,
    io(async (id) => (({ a: 0, b: 7 }) as Record<string, number>)[id] ?? null),
  );
  same(names(store.today), ['trip:t', 'ski:b', 'ski:c']);
  deepEq(store.today.find((s) => s.id === 'ski:b')!.why, { is: 'lifts', open: 7, all: 20 });
  const many = new ExploreStore(data({ ski: list(9, (i) => area(`a${i}`, 24, 50 + i)) })),
    asked: string[] = [],
    shut = io(async (id) => (asked.push(id), 0));
  shut.ask = async (_, __, q) => took(40, (q.at ?? winter) + 40 * MIN, 'train', at('2027-01-14T11:00'));
  await many.update(ski, at('2027-01-14T08:45'), shut);
  deepEq([asked.length, many.today.length], [0, 4], 'closed for the night is not closed for the day');
  many.leave();
  await many.update(ski, at('2027-01-14T09:05'), shut);
  assert(asked.length === 4 && many.today.length && !many.today.some((s) => asked.includes(keyOf(s))), `${asked}`);
});
await testAsync('nothing is shown once one has left', async () => {
  const store = patient(new ExploreStore(three)),
    stop = new AbortController();
  let isLeft = false;
  const page = store.update(like({ kinds: new Set(['ski']) }), winter, {
    signal: stop.signal,
    openLifts: async () => (await until(() => isLeft), 3),
    ask: async (_, __, q) => train(q, winter),
  });
  await until(() => store.today.some((s) => s.isAsked));
  await new Promise((r) => setTimeout(r, 10));
  stop.abort();
  const was = JSON.stringify(store.today);
  isLeft = true;
  await page;
  eq(JSON.stringify(store.today), was);
  // (and a question that hangs holds nothing up)
  const other = patient(new ExploreStore(three)),
    end = new AbortController(),
    run = other.update(like(), winter, {
      signal: end.signal,
      ask: (_s, _f, _q) => new Promise((_, no) => end.signal.addEventListener('abort', () => no(new Error('gone')))),
    });
  await until(() => other.today.length > 0);
  end.abort();
  await run;
  deepEq([other.today.length, other.isUnanswered], [3, false], 'what was chosen stays');
});
await testAsync('left open over night nothing is "today" any more', async () => {
  const store = new ExploreStore(three);
  await store.update(like(), winter, { ask: async () => took(40, winter + 40 * MIN) });
  assert(store.cover.length);
  store.turnDay(winter + HOUR);
  assert(store.cover.length, 'the same day');
  store.turnDay(winter + DAY);
  deepEq([store.cover.length, store.today.length, store.isReady, store.later.length > 0], [0, 0, false, true]);
  store.turnDay(winter + 5 * DAY);
  eq(store.later.length, 0);
});
await testAsync(
  'offline: how far away they are, one try each time, and the times once there is a network',
  async () => {
    const store = new ExploreStore(three);
    let asked = 0,
      isUp = false;
    const io = { ask: (async () => (asked++, isUp ? took(40, sunday + 40 * MIN) : down())) as Ask };
    await store.update(like(), sunday, io);
    assert(store.isUnanswered && store.today.length === 3 && store.today.every((s) => s.travel === null));
    const first = asked;
    await store.update(like(), sunday + MIN, io);
    eq(asked, first + 1);
    isUp = true;
    await store.update(like(), sunday + 2 * MIN, io);
    assert(!store.isUnanswered && store.today.every((s) => s.travel));
  },
);
await testAsync('a time that has gone by is asked again, and offline only the time goes', async () => {
  const store = new ExploreStore(data({ ski: [area('a', 24, 50)] })),
    here = (km = 0) => like({ kinds: new Set(['ski']), here: north(km) }),
    answer = took(40, winter + 50 * MIN, 'train', winter + 10 * MIN);
  let asked = 0;
  const io = { ask: (async () => (asked++, answer)) as Ask },
    counts: number[] = [];
  for (const [km, s] of [
    [0, 0],
    [0, 120],
    [0.2, 180],
    [0.2, 420],
  ])
    await store.update(here(km), winter + s * 1000, io), counts.push(asked);
  deepEq(
    counts.map((n) => n - counts[0]),
    [0, 0, 1, 2],
    'walked on, then leaving soon',
  );
  await store.update(here(), winter + 700_000, { ask: async () => down() });
  deepEq(store.today[0].travel, { ...answer, leave: null });
});

group('The evening and the weekend');
await testAsync(
  'one left for today: tomorrow’s after it, with the days further down; with two tomorrow can wait',
  async () => {
    const now = at('2027-01-14T17:30'),
      concert = event('e', '2027-01-14', '19:30', '22:00', 5),
      store = new ExploreStore(plenty),
      lifts: string[] = [];
    let asked = 0;
    await store.update(evening([concert]), now, {
      openLifts: async (id) => (lifts.push(id), 0),
      ask: async (_, __, q) => (asked++, train(q, now)),
    });
    deepEq(
      [names(store.today), store.cover[0].id, days(store.cover), lifts, store.lack],
      [['event:e'], 'event:e', [null, 15, 15, 15], [], null],
    );
    deepEq(
      store.cover.slice(0, 2).map((s) => plainText(kicker(s, now))),
      ['Event · today', 'Skiing · tomorrow'],
    );
    eq(promise(store.cover[1], now)?.leave, 'Leave 08:00');
    deepEq([...new Set(days(store.later))], [16, 17]);
    eq(new Set(names(all(store))).size, all(store).length, 'nothing twice');
    assert(asked <= MOST_ASKS);
    const two = new ExploreStore(plenty);
    await two.update(evening([concert, event('f', '2027-01-14', '20:00', '22:00', 4)]), now, {
      ask: async (_, __, q) => train(q, now),
    });
    deepEq(days(two.cover), [null, null]);
  },
);
await testAsync('nothing left for today: tomorrow’s, and after midnight the same ones are today’s', async () => {
  const store = new ExploreStore(plenty),
    now = at('2027-01-14T23:50'),
    night = at('2027-01-15T00:10');
  let asked = 0;
  const io = {
    ask: (async (_, __, q) => (
      asked++, eq(store.lack, null, 'nobody says there is nothing while tomorrow is being asked about'), train(q, now)
    )) as Ask,
  };
  await store.update(evening(), now, io);
  deepEq(
    [store.today.length, days(store.cover), sorted(new Set(store.cover.map((s) => s.kind))), store.isTodayOver],
    [0, [15, 15, 15, 15], ['ski', 'trip'], true],
  );
  const first = asked,
    shown = names(store.cover);
  await store.update(evening(), now + MIN, io);
  eq(asked, first);
  store.turnDay(night);
  deepEq([names(store.cover), names(store.today)], [shown, shown]);
  await store.update(evening(), night, io);
  deepEq([names(store.cover), [...new Set(store.cover.map((s) => dayWord(s.day, night)))]], [shown, ['today']]);
  // first seen in the middle of the day after, some of it may be over; and shortly before eight what one had to leave for is not promised
  const late = new ExploreStore(plenty),
    ten = at('2027-01-14T22:00');
  await late.update(evening(), ten, {
    ask: async (s, _, q) =>
      s.kind === 'ski' ? took(40, at('2027-01-15T08:00'), 'train', at('2027-01-15T07:20')) : train(q, ten),
  });
  same(new Set(late.cover.map((s) => s.kind)), ['ski', 'trip']);
  late.turnDay(at('2027-01-15T07:50'));
  deepEq([...new Set(late.cover.map((s) => s.kind))], ['trip']);
  late.turnDay(at('2027-01-16T14:00'));
  deepEq([late.cover.length, late.isReady], [0, false]);
});
await testAsync('just after midnight: today’s, as of the morning', async () => {
  const store = new ExploreStore(plenty),
    now = at('2027-01-15T00:10'),
    asked: When[] = [];
  await store.update(evening(), now, { ask: async (_, __, q) => (asked.push(q), train(q, now)) });
  deepEq(days(store.cover), [null, null, null, null]);
  assert(asked.every((q) => q.at !== null && q.at >= at('2027-01-15T07:00')));
});
await testAsync('the weekend, without the day that is on the cover', async () => {
  const on = (s: string) => weekend(at(s)).map((d) => ((p) => `${p.day} ${p.hour}`)(swissParts(d)));
  deepEq([on('2027-01-14T18:00'), on('2027-01-16T09:00'), on('2027-01-17T09:00')], [['16 8', '17 8'], ['17 8'], []]);
  for (const [s, cover, later] of [
    ['2027-01-15T21:00', 16, [17, 17, 17]],
    ['2027-01-16T21:00', 17, []],
    ['2027-01-17T21:00', 18, []],
  ] as const) {
    const store = new ExploreStore(plenty),
      now = at(s);
    await store.update(evening(), now, { ask: async (_, __, q) => train(q, now) });
    deepEq([days(store.cover), days(store.later)], [[cover, cover, cover, cover], later], s);
    assert(!store.later.some((l) => names(store.cover).includes(l.id)) && store.isLaterWeekend === later.length > 0, s);
  }
  const store = new ExploreStore(
      data({
        ski: [...three.ski, area('d', 24, 56), area('e', 24, 58)],
        trips: [...three.trips, ...list(6, (i) => trip(`t${i}`, 14 + i))],
      }),
    ),
    asked: When[] = [];
  await store.update(like(), winter, { ask: async (_, __, q) => (asked.push(q), train(q, winter)) });
  deepEq(days(store.later), [16, 16, 17, 17]);
  assert(
    !store.later.some((l) => names(store.today).includes(l.id)) &&
      asked.length <= MOST_ASKS &&
      asked.some((q) => q.arrive && q.at === at('2027-01-14T10:00')),
    'at the museum as it opens',
  );
  eq(promise(store.later.find((s) => s.kind === 'ski')!, winter)?.leave, 'Leave 08:00');
});
await testAsync('the evening without a network: nothing more today, and no card that comes only to go', async () => {
  const store = new ExploreStore(plenty),
    now = at('2027-01-16T21:00'),
    covers = new Set<number>();
  let isUp = false;
  const io = { ask: (async (_, __, q) => (covers.add(store.cover.length), isUp ? train(q, now) : down())) as Ask };
  await store.update(evening(), now, io);
  deepEq(
    [store.cover.length, store.lack, store.isUnanswered, [...new Set(days(store.later))]],
    [0, 'ideas', true, [17]],
  );
  covers.clear();
  await store.update(evening(), now + MIN, io);
  deepEq([...covers], [0]);
  isUp = true;
  await store.update(evening(), now + 2 * MIN, io);
  deepEq([days(store.cover), store.lack, store.later.length], [[17, 17, 17, 17], null, 0]);
  const one = new ExploreStore(plenty);
  await one.update(evening([event('e', '2027-01-16', '21:30', '23:00', 2)]), now, { ask: async () => down() });
  deepEq([names(one.cover), one.lack], [['event:e'], null]);
  const none = new ExploreStore(three),
    late = at('2027-01-17T21:00');
  await none.update(like({ kinds: new Set(['trip']) }), late, { ask: async (_, __, q) => train(q, late) });
  deepEq(
    [none.cover.length + none.later.length, none.lack, none.isTodayOver],
    [0, 'ideas', true],
    'the museum is closed on Mondays',
  );
});
await testAsync(
  'nobody answers: one round shows it, then one question each time, not always the same; and one that always fails holds nothing up',
  async () => {
    const store = new ExploreStore(plenty),
      asked: string[] = [],
      io = { ask: (async (s) => (asked.push(s.id), down())) as Ask };
    for (let i = 0; i < 3; i++) await store.update(pictured(['t3', 't5']), winter + i * MIN, io);
    eq(asked.length, 4, `${asked}`);
    assert(asked[2] !== asked[3]);
    const other = new ExploreStore(plenty);
    await other.update(evening(), at('2027-01-14T22:00'), {
      ask: async (s, _, q) => (s.id === 'ski:a' ? down() : train(q, winter)),
    });
    assert(other.later.length);
    const events = [event('e', '2027-01-14', '19:30', '22:00', 5), event('f', '2027-01-14', '20:00', '22:00', 4)],
      now = at('2027-01-14T17:30'),
      one = new ExploreStore(plenty);
    const look = (i: number, fails = true) =>
      one.update(evening(events), now + i * MIN, {
        ask: async (s, _, q) => (fails && s.id === 'event:f' ? down() : train(q, now + i * MIN)),
      });
    await look(0);
    deepEq(days(one.cover), [null], 'it still counts as left');
    for (let i = 1; i < 5; i++) {
      await look(i);
      deepEq(
        [days(one.cover), [...new Set(days(one.later))]],
        [
          [null, 15, 15, 15],
          [16, 17],
        ],
        `minute ${i}`,
      );
    }
    await look(5, false);
    same(names(one.cover), ['event:e', 'event:f'], 'it has an answer after all');
  },
);
await testAsync('a short failure in the morning: today is not over, and no card of tomorrow’s comes', async () => {
  const store = new ExploreStore(plenty),
    seen = new Set<number | null>();
  let isUp = false,
    answered = 0;
  const io = {
    ask: (async (_, __, q) => (
      days(store.cover).forEach((d) => seen.add(d)),
      answered++,
      isUp || answered === 1 || (q.at ?? 0) > at('2027-01-15T00:00') ? train(q, winter) : down()
    )) as Ask,
  };
  await store.update(evening(), winter, io);
  deepEq([days(store.cover), store.isTodayOver], [[null], false]);
  isUp = true;
  await store.update(evening(), winter + MIN, io);
  deepEq([days(store.cover), [...seen], [...new Set(days(store.later))]], [[null, null, null, null], [null], [16, 17]]);
});
await testAsync(
  'some questions are left for tomorrow’s, and where they do not suffice nobody says that there is nothing',
  async () => {
    const d = data({ trips: list(30, (i) => trip(`t${i}`, 14 + i, 'Mo-Su 10:00-22:00')) }),
      c = like({ kinds: new Set(['trip']) }),
      now = at('2027-01-14T17:30'),
      store = new ExploreStore(d),
      asked: boolean[] = [];
    await store.update(c, now, {
      ask: async (_, __, q) =>
        ((isToday) => (asked.push(isToday), isToday ? 'none' : train(q, now)))((q.at ?? 0) < at('2027-01-15T00:00')),
    });
    assert(
      asked.length <= MOST_ASKS &&
        asked.filter((t) => !t).length >= 3 &&
        !store.cover.some((s) => s.day !== undefined && !takes(s.travel)),
      `${asked}`,
    );
    const none = new ExploreStore(d),
      lacks: unknown[] = [];
    for (let i = 0; i < 6; i++)
      await none.update(c, at('2027-01-14T23:00') + i * MIN, { ask: async () => 'none' }), lacks.push(none.lack);
    deepEq([lacks[0], lacks.at(-1), none.cover.length], [null, 'ideas', 0]);
  },
);
await testAsync(
  'the page is left while tomorrow’s are being asked about: nobody comes back to grey cards',
  async () => {
    const now = at('2027-01-14T22:00');
    for (const i of [-1, 0, 1]) {
      const store = i < 0 ? patient(new ExploreStore(plenty)) : new ExploreStore(plenty),
        stop = new AbortController();
      if (i >= 0) store.patience = 0;
      const run = store.update(evening(), now, {
        signal: stop.signal,
        ask: () => new Promise((_, no) => stop.signal.addEventListener('abort', () => no(new Error('gone')))),
      });
      await until(() => store.cover.length > 1 && (i < 0 || !store.cover.some((s) => s.isAsked)));
      const id = store.cover[Math.max(0, i)].id;
      if (i > 0) store.inFront = id;
      stop.abort();
      store.leave();
      await run;
      deepEq(
        [names(store.cover), store.lack],
        [i < 0 ? [] : [id], null],
        'the one that was opened stays, without a time too',
      );
      if (i >= 0) continue;
      await store.update(evening(), now + MIN, { ask: async (_, __, q) => train(q, now) });
      store.leave();
      deepEq(days(store.cover), [15, 15, 15, 15]);
    }
  },
);
await testAsync('something comes up for today: tomorrow’s go at once', async () => {
  const store = new ExploreStore(plenty),
    now = at('2027-01-14T17:30'),
    seen: (number | null)[] = [];
  await store.update(evening(), now, { ask: async (_, __, q) => train(q, now) });
  deepEq(days(store.cover), [15, 15, 15, 15]);
  await store.update(evening(list(3, (i) => event(`e${i}`, '2027-01-14', '19:30', '22:00', 5 + i))), now + MIN, {
    ask: async (_, __, q) => (seen.push(...days(store.cover)), train(q, now)),
  });
  assert(seen.length && !seen.includes(15) && !store.isTodayOver, `${seen}`);
});

group('With a photo first');
/** At no moment is anything on the cover twice, too much, or a plain one in grey or beside two photos. */
function sane(store: ExploreStore, photos: string[], where: string) {
  const { cover } = store,
    plain = cover.filter((s) => !photos.includes(keyOf(s)));
  assert(
    new Set(names(cover)).size === cover.length &&
      cover.length <= MOST &&
      !store.more.some((m) => names(cover).includes(m.id)),
    `${where}: ${names(cover)}`,
  );
  if (plain.length)
    deepEq(names(cover), [cover[0].id, plain[0].id], where), assert(!plain[0].isAsked && takes(plain[0].travel), where);
}
const photographed = async (store: ExploreStore, these: string[], now: number, o: Partial<Circumstances> = {}) => {
  await store.update({ ...pictured(these), ...o }, now, {
    ask: async (_, __, q) => (sane(store, these, `asked at ${now}`), train(q, now)),
  });
  sane(store, these, `at ${now}`);
};
await testAsync(
  'those with a photo are on the cover, the others further down; what one does somewhere always has one',
  async () => {
    const store = new ExploreStore(plenty),
      two = new ExploreStore(plenty),
      ski = new ExploreStore(plenty);
    await photographed(store, ['t3', 't5', 't7'], winter);
    same(keys(store.cover), ['t3', 't5', 't7']);
    deepEq(
      [store.more.length, days([...store.cover, ...store.more]), store.lack, new Set(names(all(store))).size],
      [3, [null, null, null, null, null, null], null, all(store).length],
    );
    deepEq(
      names(store.cover),
      ids(ask(winter, { trips: plenty.trips.filter((t) => ['t3', 't5', 't7'].includes(t.id)) })),
      'in the order it would be without the others',
    );
    await photographed(two, ['t3', 't5'], winter);
    deepEq([sorted(keys(two.cover)), two.more.length], [['t3', 't5'], 3]);
    await ski.update({ ...pictured([]), kinds: new Set(['trip', 'ski']) }, winter, {
      ask: async (_, __, q) => train(q, winter),
    });
    deepEq(
      [[...new Set(ski.cover.map((s) => s.kind))], [...new Set(ski.more.map((s) => s.kind))]],
      [['ski'], ['ski']],
      'an example is better than none',
    );
  },
);
await testAsync('a single photo has one without behind it, and without any the page says where they are', async () => {
  const one = new ExploreStore(plenty),
    none = new ExploreStore(plenty);
  await photographed(one, ['t5'], winter);
  deepEq([one.cover.length, keyOf(one.cover[0]), one.more.length], [2, 't5', 3]);
  const was = names(one.cover);
  await photographed(one, ['t5'], winter + MIN);
  deepEq(names(one.cover), was);
  await photographed(none, [], winter);
  deepEq([none.cover.length, none.more.length, none.lack, none.isTodayOver], [0, 4, 'photos', false]);
  const night = new ExploreStore(plenty);
  await photographed(night, [], at('2027-01-14T22:00'));
  deepEq(
    [night.cover.length, [...new Set(days(night.more))], night.lack, night.isTodayOver],
    [0, [15], 'photos', true],
  );
  night.turnDay(at('2027-01-15T00:10'));
  deepEq([night.more.length > 0, night.lack, night.isTodayOver], [true, 'photos', false]);
});
await testAsync('a photo that fails moves nothing; after a while away it counts', async () => {
  const store = new ExploreStore(plenty),
    look = async (these: string[], s: number) => (
      await store.update(pictured(these), winter + s * 1000, { ask: async (_, __, q) => train(q, winter + s * 1000) }),
      [names(store.cover), names(store.more)]
    );
  const first = await look(['t3', 't5', 't7'], 0);
  eq(first[0].length, 3);
  deepEq(await look(['t5'], 60), first);
  const more = await look(['t0', 't1', 't2', 't3', 't5', 't7'], 120);
  deepEq([more[1], more[0].slice(0, 3)], [first[1], first[0]]);
  same((await look(['t5', 't7'], 1200))[0], ['trip:t5', 'trip:t7']);
});
await testAsync('the plain one gets its photo, and stays only where it belongs', async () => {
  const store = new ExploreStore(plenty);
  await photographed(store, ['t5'], winter);
  const guest = keyOf(store.cover[1]),
    four = ['t5', guest, ...['t0', 't1', 't2', 't3', 't4', 't6', 't7'].filter((k) => k !== guest).slice(-2)];
  await photographed(store, four, winter + 400_000);
  deepEq([sorted(keys(store.cover)), keyOf(store.cover[0])], [sorted(four), 't5']);
  const night = new ExploreStore(plenty),
    now = at('2027-01-14T22:00'),
    later = at('2027-01-15T00:10');
  await photographed(night, ['t5'], now);
  const shown = names(night.cover);
  deepEq(days(night.cover), [15, 15]);
  night.turnDay(later);
  deepEq(names(night.cover), shown);
  sane(night, ['t5'], 'midnight');
  await photographed(night, ['t5'], later + MIN, { here: north(12) });
  // whoever looks at it keeps it while more photos come
  const looked = new ExploreStore(plenty);
  await photographed(looked, ['t5'], winter);
  looked.inFront = looked.cover[1].id;
  const more = ['t5', ...['t0', 't1'].filter((k) => 'trip:' + k !== looked.inFront).slice(0, 1)],
    see = (s: number) =>
      looked.update(pictured(more), winter + s * 1000, { ask: async (_, __, q) => train(q, winter) });
  await see(400);
  deepEq([looked.cover.length, looked.cover[2].id], [3, looked.inFront], 'it does not go away under a finger');
  looked.inFront = null;
  await see(460);
  same(keys(looked.cover), more);
});
await testAsync(
  'a place with two entries is one way; and something plain for today is further down while tomorrow’s photos are on the cover',
  async () => {
    const d = data({
      trips: [
        trip('castle', 14, 'Mo-Su 10:00-17:00'),
        trip('museum', 14.01, 'Mo-Su 10:00-17:00'),
        trip('other', 20, 'Mo-Su 10:00-17:00'),
      ],
    });
    for (const now of [winter, at('2027-01-14T22:00')]) {
      const store = new ExploreStore(d);
      await store.update(pictured(['castle']), now, { ask: async (_, __, q) => train(q, now) });
      deepEq(keys(all(store)), ['castle', 'other']);
    }
    const store = new ExploreStore({ ...plenty, trips: [...plenty.trips, trip('late', 11, 'Mo-Su 10:00-22:00')] }),
      now = at('2027-01-14T17:30');
    await store.update(pictured(['t3', 't5', 't7']), now, { ask: async (_, __, q) => train(q, now) });
    deepEq(
      [sorted(keys(store.cover)), days(store.cover), keyOf(store.more[0]), days(store.more)[0]],
      [['t3', 't5', 't7'], [15, 15, 15], 'late', null],
    );
  },
);

/** What has a photo of its own: these day trips and these areas. */
const owned = (trips: string[], others: string[]) => ({
  ...pictured(trips),
  kinds: new Set<Kind>(['trip', 'ski']),
  own: () => new Set([...trips.map((k) => 'trip:' + k), ...others]),
});
await testAsync(
  'further down too: first what has a photo of its own, a longer way for it, a full row, and one without only where there is nothing else',
  async () => {
    const io = (now: number) => ({ ask: (async (_, __, q) => train(q, now)) as Ask }),
      far = trip('far', 72, 'Mo-Su 10:00-17:00'),
      night = at('2027-01-14T22:00');
    for (const now of [winter, night]) {
      const store = new ExploreStore({ ...plenty, trips: [...plenty.trips, far] }),
        these = ['t1', 't2', 't3', 'far'];
      await store.update(owned(these, ['ski:s3']), now, io(now));
      eq(store.more.length, 3);
      // (two of the four with one are on the cover, beside two ski areas)
      deepEq(
        sorted([...keys(store.cover), ...keys(store.more)].filter((k) => these.includes(k) || k === 's3')),
        sorted([...these, 's3']),
        `${names(store.cover)} ${names(store.more)}`,
      );
      assert(
        store.more.every((s) => these.includes(keyOf(s)) || s.kind === 'ski'),
        'no plain one',
      );
      if (now === winter) deepEq(new Set(names(all(store))).size, all(store).length);
    }
    const few = new ExploreStore(plenty);
    await few.update(
      {
        ...pictured(['t1', 't2', 't3', 't4', 't5']),
        own: () => new Set(['trip:t1', 'trip:t2', 'trip:t3', 'trip:t4', 'trip:t5']),
      },
      winter,
      io(winter),
    );
    deepEq(
      [
        few.cover.length,
        few.more.length,
        ['t1', 't2', 't3', 't4', 't5'].includes(keyOf(few.more[0])),
        few.more.slice(1).some((s) => ['t1', 't2', 't3', 't4', 't5'].includes(keyOf(s))),
      ],
      [4, 3, true, false],
    );
  },
);
test('of a day, what has a photo of its own comes first, and stays when it has none any more', () => {
  const d = {
      ski: list(5, (i) => area(`a${i}`, 24, 50 + i)),
      hikes: list(12, (i) => hike(`${i + 1}.01`, i + 1)),
      trips: list(12, (i) => trip(`t${i}`, 11 + i)),
    },
    own = new Set(['ski:a4', 'hike:12.01', 'trip:t11']);
  deepEq(ids(ask(winter, d, { own })).slice(0, 3), ['ski:a4', 'hike:12.01', 'trip:t11']);
  deepEq(sorted(ids(ask(winter, d, { own: new Set(), kept: [...own] })).slice(0, 3)), sorted(own));
  deepEq(
    [
      ids(ask(winter, { trips: [trip('t', 95, 'Mo-Su 10:00-17:00')] })),
      ids(ask(winter, { trips: [trip('t', 74, 'Mo-Su 10:00-17:00')] }, { isFar: true })),
    ],
    [[], ['trip:t']],
  );
});

group('The words');
const one = (why: Why, o: Partial<Suggestion> = {}): Suggestion => ({
  id: 'ski:a',
  kind: 'ski',
  name: 'A',
  why,
  at: bern,
  km: 50,
  travel: null,
  ...o,
});
test('what is opened belongs to the day it is for, and "Directions" plans what was promised', () => {
  const [eve, night, noon, next, leave] = [
      '2027-01-14T22:00',
      '2027-01-15T00:10',
      '2027-01-15T12:00',
      '2027-01-16T00:01',
      '2027-01-15T08:12',
    ].map(at),
    s = one({ is: 'lifts', open: null, all: 4 }, { travel: took(86, leave + 86 * MIN, 'train', leave) }),
    morrow = { ...s, day: at('2027-01-15T08:00') };
  deepEq([isOver(s, eve, eve + HOUR), isOver(s, eve, night)], [false, true], '"today" would be yesterday');
  deepEq(
    [eve, night, noon, next].map((n) => isOver(morrow, eve, n)),
    [false, false, false, true],
  );
  deepEq(
    [eve, night].map((n) => plainText(kicker(morrow, n))),
    ['Skiing · tomorrow', 'Skiing · today'],
  );
  deepEq(
    [eve, night, noon].map((n) => directions(morrow, n)),
    [{ arrive: false, at: leave }, { arrive: false, at: leave }, NOW],
    'that one has left: now',
  );
  const gone = at('2027-01-15T09:30'),
    museum = one(
      { is: 'visit', kind: 'museum', from: '10:00', until: '17:00' },
      {
        id: 'trip:m',
        kind: 'trip',
        day: morrow.day,
        travel: took(40, at('2027-01-15T10:00'), 'train', at('2027-01-15T09:20')),
      },
    );
  deepEq(
    [
      directions(museum, gone),
      directions({ ...museum, travel: withoutTime(museum.travel!) }, gone),
      isGone(museum.travel, gone),
    ],
    [NOW, NOW, true],
  );
  deepEq(
    directions(
      one(
        { is: 'sight', kind: 'park' },
        { km: 1, travel: took(15, at('2027-01-15T07:15'), null, at('2027-01-15T07:00')) },
      ),
      at('2027-01-15T03:00'),
    ),
    { arrive: false, at: at('2027-01-15T07:00') },
  );
  deepEq(directions({ ...morrow, travel: null }, eve), { arrive: false, at: morrow.day });
  deepEq(
    [eve, noon].map((n) => directions({ ...museum, travel: null }, n)),
    [{ arrive: true, at: at('2027-01-15T10:00') }, NOW],
  );
});
test('facts, notes and promises', () => {
  const say = (why: Why) => said(one(why), winter);
  deepEq(
    [
      say({ is: 'lifts', open: 42, all: 60 }),
      say({ is: 'lifts', open: null, all: 24 }),
      say({ is: 'hike', minutes: 195, light: winter }),
      say({ is: 'visit', kind: 'zoo', until: '17:00' }),
      say({ is: 'visit', kind: 'zoo', from: '10:00', until: '17:00' }),
      say({ is: 'visit', kind: 'viewpoint' }),
      say({ is: 'check', kind: 'castle' }),
      say({ is: 'sight', kind: 'town' }),
      say({ is: 'event', start: at('2027-01-14T08:00'), end: at('2027-01-14T12:00'), venue: 'Hall' }),
      say({ is: 'event', start: at('2027-01-14T14:00'), end: null, venue: 'Hall' }),
    ],
    [
      '42 lifts open',
      'Ski area · 24 ski lifts',
      'Hike of 3 h 15 min',
      'Zoo · until 17:00',
      'Zoo · opens 10:00',
      'Viewpoint',
      'Castle · check the opening hours',
      'Historic town',
      'until 12:00 · Hall',
      '14:00 · Hall',
    ],
  );
  const p = (travel: Travel | null, o: Partial<Suggestion> = {}) =>
    promise(one({ is: 'lifts', open: null, all: 2 }, { travel, km: 12.4, ...o }), winter);
  deepEq(p(took(84, winter, 'train', at('2027-01-14T09:41'))), { leave: 'Leave 09:41', there: 'there in 1 h 24 min' });
  deepEq(
    [p(took(29, winter)), p(took(8, winter, null)), p(null), p('none')],
    [
      { leave: null, there: '29 min away' },
      { leave: 'Leave now', there: '8 min walk' },
      { leave: null, there: '12 km away' },
      null,
    ],
  );
  deepEq(
    [way(65, 'cable'), away(0.4), snowNote(winter), snowNote(at('2027-08-01T12:00'))],
    [
      '1 h 05 min by cable car',
      '400 m away',
      'Above about 1000 m there is usually snow on the ways at this time of the year.',
      null,
    ],
  );
});
test('names one looks forward to', () => {
  const title = ([from, to]: string[]) => ends(from, to),
    towns = (from: string, to: string) => invitation(hike('1.01', 1, { from, to }));
  deepEq(
    [
      ['Frauenkappelen', 'Bern, Bärenpark'],
      ['Zermatt, Blauherd', 'Zermatt, Sunnegga'],
      ['Grindelwald (Eigergletscher)', 'Grindelwald (Alpiglen)'],
      ['Zermatt, Furi', 'Zermatt'],
      ['Luzern', 'Luzern, Seeburg'],
      ['Bremgarten (AG)', 'Muri (AG)'],
    ].map(title),
    [
      'Frauenkappelen – Bern, Bärenpark',
      'Zermatt, Blauherd – Sunnegga',
      'Grindelwald, Eigergletscher – Alpiglen',
      'Furi – Zermatt',
      'Luzern – Seeburg',
      'Bremgarten – Muri',
    ],
  );
  deepEq(
    [
      towns('Bern, Bärenpark', 'Münsingen, Schützenfahrbrügg'),
      towns('Vaduz (Gaflei, FL)', 'Sargans'),
      towns('Rapperswil SG', 'Stäfa'),
      towns('Zermatt, Blauherd', 'Zermatt, Sunnegga'),
    ],
    ['Bern – Münsingen', 'Vaduz – Sargans', 'Rapperswil – Stäfa', 'Zermatt, Blauherd – Sunnegga'],
  );
  eq(invitation(hike('1.01', 1, { isWhole: true })), 'Way 1.01', 'all of a route: its own name');
  const h = hike('1.01', 1, { from: 'Bern, Bärenpark', to: 'Münsingen, Bad' });
  eq(
    stretch(
      one({ is: 'hike', minutes: 1, light: 1 }, { id: 'hike:1.01', kind: 'hike', name: invitation(h) }),
      data({ hikes: [h] }),
    ),
    'Bern, Bärenpark – Münsingen, Bad',
  );
  const bike = (name: string, lifts: number) =>
    ((s) => [plainText(nameOf(s)), said(s, winter)])(
      one({ is: 'trails', km: 133, lifts }, { id: 'bike:a', kind: 'bike', name }),
    );
  deepEq(
    [bike('Bern', 1), bike('Aletsch Arena', 5), bike('Airolo – Pesciüm', 2)],
    [
      ['Mountain biking around Bern', '133 km of trails'],
      ['Aletsch Arena', 'Mountain biking · 133 km'],
      ['Airolo – Pesciüm', 'Mountain biking · 133 km'],
    ],
  );
});

group('The files');
const read = (f: string) => JSON.parse(fs.readFileSync(path.join(ROOT, 'data/explore', f + '.json'), 'utf8')),
  real = readData(Object.fromEntries(FILES.map((f) => [f, read(f)]))),
  photos = read('photos') as Photos;
test('the lists are the iPhone app’s, in Switzerland, with a name each', () => {
  deepEq(
    [real.ski.length > 200, real.mtb.length > 100, real.hikes.length > 900, real.trips.length > 400],
    [true, true, true, true],
  );
  for (const kind of ['town', 'viewpoint', 'park', 'bridge', 'fountain'])
    assert(
      real.trips.some((t) => t.isOutside && t.kind === kind),
      kind,
    );
  assert(
    real.trips.every((t) => (t.hours ? !t.isOutside : t.isOutside || t.isOpenAir)),
    'without hours only what lies in the open',
  );
  for (const p of [
    ...[...real.ski, ...real.mtb].flatMap((a) => (a.door ? [a.door] : [])),
    ...real.hikes.map((h) => h.start),
    ...real.trips.map((t) => t.at),
  ])
    assert(p[1] > 45.7 && p[1] < 47.9 && p[0] > 5.8 && p[0] < 10.6, `${p}`);
  assert(real.hikes.filter((h) => h.isWhole).length > 100 && real.hikes.every((h) => invitation(h) && hikeTitle(h)));
});
test('real days in five towns: something to suggest, varied, and quick to find', () => {
  const started = performance.now();
  for (const here of [bern, [8.5402, 47.3782], [8.947, 46.0055], [6.1426, 46.2102]] as LngLat[])
    for (const now of [winter, summer]) {
      const l = choose(question({ now, here, data: real }));
      assert(l.length >= 3 && new Set(l.map((s) => s.kind)).size >= 2, `${here} ${names(l)}`);
    }
  for (const here of [bern, [7.628, 46.758]] as LngLat[])
    for (let day = 11; day <= 24; day++) {
      const l = choose(question({ now: at(`2027-01-${day}T09:00`), here, data: real, kinds: new Set(['trip']) }));
      assert(
        l.length === 4 && new Set(l.map((s) => sortOf(real.trips.find((t) => t.id === keyOf(s))!))).size >= 3,
        `${day}: ${names(l)}`,
      );
    }
  assert(performance.now() - started < 8000);
});
test('the lists: the nearest first, by words, by village and without hyphens', () => {
  const d = data({
      ski: [area('Far', 4, 60), area('Near', 4, 20), noStop(area('Nostop', 1, 2))],
      hikes: [hike('1.01', 5), hike('145.00', 2, { isFree: true })],
      trips: [
        trip('Castle', 9),
        trip('Zoo', 2, undefined, { wheelchair: 'yes' }),
        sight('Murten', 'town', 25),
        sight('Mosesbrunnen', 'fountain', 1),
      ],
    }),
    got = (l: List, q = '', isFree = false) => find(l, d, bern, q, isFree).map((r) => r.id);
  deepEq(
    [got('ski'), got('ski', ' fa '), got('hikes'), got('hikes', '', true)],
    [['Near', 'Far', 'Nostop'], ['Far'], ['1.01'], ['145.00']],
  );
  deepEq(
    [got('trips'), got('trips', '', true), got('trips', 'moses')],
    [['Zoo', 'Castle', 'Murten'], ['Zoo'], ['Mosesbrunnen']],
    'a fountain is no day trip',
  );
  const areas = (q: string) => find('ski', real, bern, q).map((r) => r.id);
  for (const id of ['parsenn', 'jakobshorn', 'pischa', 'rinerhorn']) assert(areas('davos').includes(id), id);
  for (const [q, id] of [
    ['hochybrig', 'hoch-ybrig'],
    ['Hoch Ybrig', 'hoch-ybrig'],
    ['st moritz', 'st-moritz-zuoz'],
    ['pontresina', 'diavolezza-lagalb'],
  ])
    assert(areas(q).includes(id), `${q}: ${areas(q)}`);
  deepEq(
    [areas('...').length, areas('da').includes('jakobshorn'), areas('').length],
    [0, false, real.ski.length],
    'two letters say little of a village',
  );
  eq(LISTS.length, 4);
});

group('In German, French and Italian');
test('every text of the page is in the app’s own words', () => {
  // (as apps/web/src/translate.ts asks for them: numbers as {1}, {2}; what is only a number and a unit stays)
  const asked = new Set<string>(),
    add = (t: string) => {
      let n = 0;
      const key = t.trim().replace(/(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/gu, () => `{${++n}}`);
      if (/\p{L}/u.test(key.replace(/\{\d+\}/g, '').replace(/(?<!\p{L})(?:m|km|min|h)(?!\p{L})/gu, ''))) asked.add(key);
    };
  for (const f of ['index', 'cover', 'idea', 'list', 'open', 'poster', 'words'])
    for (const [, t] of fs
      .readFileSync(path.join(ROOT, `apps/web/src/explore/${f}.ts`), 'utf8')
      .replace(/^\s*(\/\/|\/\*).*$/gm, '')
      .matchAll(/'((?:Example photo: |Photo: |[A-Z][a-z]+)[^'\n]*)'/g))
      if (!/^(Arrow|Escape|Enter|Sunday )/.test(t)) add(t);
  for (const now of [winter, summer])
    for (const kinds of KINDS)
      for (const day of [undefined, now + DAY])
        for (const s of choose(question({ now, here: bern, data: real, kinds: new Set([kinds]) }), 30))
          for (const travel of [
            null,
            ...[40, 60, 95].flatMap((m) => [took(m, now, 'bus', now), took(m, now), took(m, now, null)]),
          ])
            for (const line of [
              kicker({ ...s, day }, now),
              facts(s, now),
              nameOf(s),
              [noteOf(s)],
              lineOf(s, undefined, real, now, 'de'),
              ...Object.values(promise({ ...s, travel }, now) ?? {}).map((x) => [x ?? '']),
            ])
              for (const p of line) if (typeof p === 'string') add(p);
  for (let m = 0; m < 12; m++) add(snowNote(Date.UTC(2027, m, 15)) ?? '');
  for (const by of ['train', 'tram', 'bus', 'boat', 'cable', null] as const)
    for (const m of [5, 60, 65]) add(way(m, by));
  for (const n of [1, 2]) for (const p of facts(one({ is: 'lifts', open: n, all: n }), winter)) add(p as string);
  assert(asked.size > 100, `${asked.size}`);
  for (const l of ['de', 'fr', 'it']) {
    const own = JSON.parse(fs.readFileSync(path.join(ROOT, `shared/i18n/${l}.json`), 'utf8')) as Record<string, string>;
    deepEq(
      [...asked].filter((k) => !own[k]),
      [],
      l,
    );
    for (const k of asked)
      eq(sorted(own[k].match(/\{\d\}/g) ?? []).join(), sorted(k.match(/\{\d\}/g) ?? []).join(), `${l}: ${k}`);
  }
});

group('The photos');
const each = [...Object.values(photos.activities), ...Object.values(photos.places)].flat();
test('each says whose it is, under a free licence, and its files are here; together at most 12 MB', () => {
  for (const p of each)
    assert(
      p.author &&
        /^(CC0|CC BY(-SA)? \d\.\d|Public domain)/i.test(p.licence) &&
        /^https:\/\/(creativecommons\.org|commons\.wikimedia\.org)\//.test(p.licenceURL) &&
        /^https:\/\/commons\.wikimedia\.org\//.test(pageOf(p)),
      `${p.name}: ${p.licence} ${p.licenceURL} ${pageOf(p)}`,
    );
  const files = new Set(fs.readdirSync(path.join(ROOT, 'data/explore/photos'))),
    used = new Set<string>();
  for (const p of each.filter((x) => x.bundled))
    for (const s of [...sourcesOf(p, true).sources.map((x) => x.srcset), sourcesOf(p, true).src]
      .flatMap((x) => x.split(', '))
      .map((x) => x.split(' ')[0]))
      if (!s.startsWith('https:')) used.add(path.basename(s));
  same(files, used, 'none missing, none too many');
  assert([...files].reduce((n, f) => n + fs.statSync(path.join(ROOT, 'data/explore/photos', f)).size, 0) < 12e6);
  eq(credits(photos).length, new Set(each.map(pageOf)).size);
  for (const p of each)
    assert(
      p.focus.every((v) => v >= 0 && v <= 1) &&
        /^#[0-9a-f]{6}$/i.test(p.tone) &&
        commonsAt(p, 500).startsWith('https://thumb.wikimedia.org/wikipedia/commons/thumb/'),
      p.name,
    );
});
const photo = (name: string, o: Partial<Photo> = {}): Photo => ({
  name,
  commons: name + '.jpg',
  author: 'A',
  licence: 'CC0 1.0',
  licenceURL: '',
  focus: [0.6, 0.5],
  tone: '#808080',
  folder: 'ab',
  bundled: 1,
  ...o,
});
test('the place’s own photo in its season, else an example, each once, and it stays', () => {
  const p: Photos = {
      activities: {
        ski: [
          photo('s1', { season: 'winter' }),
          photo('s2', { focus: [0.2, 0.5], wide: [0.2, 0.5] }),
          photo('s3', { season: 'summer' }),
        ],
        trip: [photo('x')],
      },
      places: {
        'ski/a': [photo('own')],
        'trips/v': [photo('green', { season: 'summer' }), photo('white', { season: 'winter', bundled: undefined })],
      },
    },
    shelf = (o: Partial<Shelf> = {}): Shelf => ({ missing: new Set(), doubtful: new Set(), isOnline: true, ...o });
  deepEq([seasonOf(winter), seasonOf(summer)], ['winter', 'summer']);
  deepEq(
    [
      ofPlace(p, ['trips/v'], winter, true)?.name,
      ofPlace(p, ['trips/v'], summer, true)?.name,
      ofPlace(p, ['trips/v'], winter, true, shelf({ missing: new Set(['white']) }))?.name,
      ofPlace(p, ['trips/v'], winter, false, shelf({ missing: new Set(['white']) }))?.name,
    ],
    ['white', 'green', undefined, 'green'],
    'no meadow in the snow',
  );
  deepEq(
    [
      ofKind(p, 'ski', winter)?.name,
      ofKind(p, 'ski', winter, 0, new Set(['s1']))?.name,
      ofTile(p, 'ski', winter, new Set(['s1']))?.name,
      underSidebar(p),
    ],
    ['s1', 's2', 's2', ['s2']],
  );
  const s = (id: string, kind: Kind = 'ski') =>
      one(kind === 'ski' ? { is: 'lifts', open: null, all: 2 } : { is: 'sight', kind: 'town' }, {
        id: `${kind}:${id}`,
        kind,
      }),
    got = picks(p, [s('a'), s('b'), s('c'), s('none', 'trip')], winter);
  deepEq(
    ['ski:a', 'ski:b', 'ski:c', 'trip:none'].map((id) => got.get(id)?.photo?.name),
    ['own', 's1', 's2', undefined],
    'nothing stands for a town',
  );
  deepEq([isExample(got.get('ski:a')), isExample(got.get('ski:b'))], [false, true]);
  eq(
    picks(p, [s('c'), s('b')], winter, { before: got }).get('ski:c')?.photo?.name,
    's2',
    'an example stays with its suggestion',
  );
  const v = { ...trip('v', 20), kind: 'viewpoint' };
  deepEq(
    [shelf(), shelf({ isOnline: false }), shelf({ doubtful: new Set(['white']) })].map(
      (x) => picturedTrips(p, [v], winter, x).size,
    ),
    [1, 0, 0],
  );
  eq(pickRow(p, ['trips/zz'], null, false, 'zz', winter), null);
  eq(
    lineOf(
      s('a'),
      { photo: photo('own', { line: { en: 'Down you go', de: 'Hinunter' } }), isOfPlace: true, tone: null },
      NO_DATA,
      winter,
      'de',
    )
      .map((x) => (typeof x === 'string' ? x : x.name))
      .join(),
    'Hinunter',
  );
});
test('the crop keeps the focus in the middle as far as the photo goes', () => {
  const place = { width: 400, height: 800 };
  deepEq(crop(1, [0.5, 0.5], place), { x: -200, y: 0, width: 800, height: 800 });
  deepEq([crop(1, [0.6, 0.5], place).x, crop(1, [0.1, 0.5], place).x, crop(1, [0.9, 0.5], place).x], [-280, 0, -400]);
  deepEq(
    [crop(0.5, [0.5, 0.5], { width: 400, height: 200 }).y, crop(0.5, [0.5, 0.5], { width: 400, height: 200 }, 0.3).y],
    [-300, -340],
  );
});
test('the shade is as deep as white words need on that very part, in the photo’s own hue, and no deeper', () => {
  const snow: Rgb = [0.92, 0.94, 0.98],
    pine: Rgb = [0.05, 0.12, 0.06],
    shade = shadeFor(list(100, () => snow))!,
    on = contrast(luminance(times(snow, shade)));
  assert(on >= WORDS && on < WORDS * 1.12, `${on}`);
  assert(shade[2] > shade[0] * 1.5, 'blue over snow');
  eq(shadeFor(list(100, () => pine)), null, 'dark enough');
  near(hueOf([[0.2, 0.6, 0.2]]), 1 / 3, 0.01);
  near(hueOf([[0.5, 0.5, 0.5]]), 0.58, 0, 'without colour the blue of a shadow');
  const g = { width: 2, height: 2, pixels: [snow, pine, pine, snow] };
  deepEq(pixelsIn(g, { x: 0, y: 0, width: 100, height: 100 }, { x: 0, y: 0, width: 50, height: 50 }), [snow]);
  deepEq(pixelsIn(g, { x: -100, y: 0, width: 200, height: 100 }, { x: 0, y: 0, width: 100, height: 50 }), [pine]);
});
eq(KINDS.length, 5);
finish('look_explore');
