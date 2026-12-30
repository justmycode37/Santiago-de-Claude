// A via where the trip gets on or off anyway is said on that stop's own row ("Via · Stay 30 min"), never in a second row beside it
// (apps/web/src/app/via-host.ts; ViaHost.swift and ViaHostTests.swift of the iPhone app).
//   node --experimental-test-module-mocks apps/web/tests/test_via_row.mts
import { create } from '@bufbuild/protobuf';
import {
  ChangeStopSchema,
  LegSchema,
  PlanResponseSchema,
  RideLegSchema,
  TripSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import { LiveState, Mode, WalkKind, coord, pathOf, type Leg, type RideLeg, type Quay } from '../src/kante-api.ts';
import {
  SRC_URL,
  chosen,
  deepEq,
  eq,
  finish,
  group,
  loadMod,
  nothing,
  test,
  testAsync,
  withRules,
} from './test-util.mts';
import { setupTranslateDom, type FEl } from './test_translate_sweep.mts';
import { installSheetMocks, mkQuay, mkWalkLeg } from './test_translate_names.mts';

withRules();
await (await import('../src/rules.ts')).loadRules();
const { body, el } = setupTranslateDom();
const HB: LngLat = [8.5392, 47.3779],
  at = (e: number, n: number): LngLat => [HB[0] + e / 75300, HB[1] + n / 111195];
const marker = { remove: nothing, setLngLat: nothing, _map: null };
let planned: object | null = null;
const { journeyEl } = installSheetMocks(body, el, {
  'map.ts': {
    map: { getZoom: () => 16, isZooming: () => false, on: nothing },
    dropPadding: nothing,
    CH_BOUNDS: [
      [5.9, 45.8],
      [10.5, 47.9],
    ],
    LAST_LOCATION_KEY: { set: nothing },
  },
  'search.ts': {
    destMarker: { ...marker, getLngLat: () => ({ toArray: () => HB }) },
    startMarker: marker,
    inputs: { from: {} },
    wrap: null,
  },
  'trip-ends.ts': {
    blurSearch: nothing,
    setField: nothing,
    setFollowing: nothing,
    setPlanOpen: nothing,
    setVia: nothing,
    dropVia: nothing,
    closeTimeSheet: nothing,
    updateWhenChip: nothing,
    openVia: nothing,
    rememberMode: nothing,
    topUiBottom: () => 0,
  },
  'last-way-home.ts': { wayBack: () => null },
  'platforms.ts': { PLATFORMS: new Map(), platformKey: () => '' },
  'pill.ts': {
    candidateOf: () => null,
    fitJourney: nothing,
    fitStep: nothing,
    goToStep: nothing,
    keepShown: nothing,
    leaveFromHere: nothing,
    nearTrips: async () => null,
    renderBar: nothing,
    renderJourney: nothing,
    retryJourney: nothing,
    startJourney: nothing,
    tripKey: () => '',
    updatePillTimes: nothing,
    updateProgress: nothing,
  },
  'ride-detect.ts': {
    RIDE_DETECT: {
      rank: () => ({ ranked: [], pace: 'still' }),
      detect: () => ({ win: [], heading: null }),
      snapshot: () => null,
    },
  },
  '../layers.ts': {
    LAYERS: {
      kind: () => ({ isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing }),
      top: () => '',
      onChange: () => nothing,
    },
  },
  '../toast.ts': { showToast: nothing, hideToast: nothing },
  '../engine.ts': {
    KANTE: {
      base: '',
      available: () => true,
      uicOf: () => null,
      failure: () => null,
      plan: async () => chosen(planned),
      walk: () => new Promise(nothing),
    },
  },
  '../station3d.ts': {
    Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
    indoor: { nav: null },
    stationRouter: () => ({ route: () => null, toLngLat: nothing }),
  },
});
type End = { title: string; lngLat: LngLat; kanteId?: string };
type Via = End & { stayS: number; next?: Via };
const G: { lengthKm(cs: LngLat[]): number } = await loadMod('geo.ts', SRC_URL);
const J: {
  plans(from: LngLat, dest: { lngLat: LngLat }): Promise<{ best: object } | null>;
  rideOn(s: object, trip: object, at: number): void;
  take(s: object, n: number, answer: object, now: number): boolean;
  requay(steps: object[], changed: () => void): void;
} = (await loadMod('engine-journey.ts', SRC_URL)).KanteJourney;
const S: { journey: Record<string, unknown> } = await loadMod('state.ts');
const JS: {
  buildSteps(c: object, title: string): object[];
  applyLiveTimes(steps: object[]): void;
  stopKms(st: object): number[];
  viaStep(steps: object[], station?: string, n?: number): object | null;
} = await loadMod('journey-steps.ts');
const SH: { openStops: Set<unknown> } = await loadMod('sheet.ts');
const SC: { renderSheet(): void } = await loadMod('sheet-content.ts');
const V: { placeNames(p: End[]): string[] } = await loadMod('via-host.ts');

const T = Math.floor(Date.now() / 60000) * 60 + 1800;
const quay = (id: string, p: LngLat, name: string, label = '', station = id) =>
  Object.assign(mkQuay(id, p, name, label), { stationId: `st:${station}` });
const Q = {
  thun: quay('thun', at(-9000, 0), 'Thun', '1'),
  hb11: quay('hb11', HB, 'Zürich HB', '11', 'hb'),
  hb41: quay('hb41', at(150, 0), 'Zürich HB', '41/42', 'hb'),
  quai: quay('quai', at(-120, 60), 'Zürich, Bahnhofquai/HB', 'A'),
  kreis: quay('kreis', at(-2500, 0), 'Zürich, Kreuzplatz', 'A'),
  olten: quay('olten', at(-5000, 0), 'Olten', '4'),
  uster: quay('uster', at(20000, 0), 'Uster', '2'),
};
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number, over: Quay[] = [], change: object[] = []): Leg =>
  create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        tripId: id,
        serviceDate: '2026-12-28',
        line: { name: id, category: 'S', mode: Mode.RAIL, operator: 'SBB' },
        headsign: 'x',
        geometry: '',
        live: LiveState.TIMETABLE,
        from: { seq: 1, quay: a, dep: T + dep * 60, aimedDep: T + dep * 60 },
        to: { seq: 9, quay: b, arr: T + arr * 60, aimedArr: T + arr * 60 },
        intermediate: over.map((q, k) => ({
          seq: k + 2,
          quay: q,
          arr: T + (dep + 2 + k) * 60,
          dep: T + (dep + 2 + k) * 60,
        })),
        changeStops: change,
      }),
    },
  });
const posOf = (q: Quay): LngLat => [q.pos!.lonE7 / 1e7, q.pos!.latE7 / 1e7];
const walk = (kind: WalkKind, a: Quay | End, b: Quay | End, dep: number, mins: number): Leg => {
  const p = (x: Quay | End) =>
      'title' in x ? { name: x.title, pos: coord(x.lngLat) } : { name: x.stationName, pos: x.pos, quay: x },
    ll = (x: Quay | End) => ('title' in x ? x.lngLat : posOf(x));
  return mkWalkLeg(G.lengthKm, kind, [ll(a), ll(b)], p(a), p(b), T + dep * 60, mins * 60);
};
const via = (title: string, p: LngLat, id = '', stayS = 0, next?: Via): Via => ({
  title,
  lngLat: p,
  ...(id && { kanteId: `st:${id}` }),
  stayS,
  ...(next && { next }),
});
const HOME: End = { title: 'Home', lngLat: at(-9100, 0) },
  END: End = { title: 'Uster', lngLat: at(20000, 0) };

/** The sheet's rows of stops and places, each with what is under its name. */
async function rows(legs: Leg[], v: Via | null, dest = END.title, from = HOME.title) {
  planned = create(PlanResponseSchema, {
    journeys: [{ id: 'j', dep: T, arr: T + 7200, durationS: 7200, transfers: 1, walkS: 0, walkM: 0, legs }],
  });
  const conn = (await J.plans(HOME.lngLat, { lngLat: END.lngLat }))!.best;
  Object.assign(S.journey, {
    via: v,
    conn,
    from,
    steps: [],
    step: 0,
    overview: true,
    list: false,
    dest: { ...END, title: dest },
    options: { list: [conn], best: conn },
  });
  S.journey.steps = JS.buildSteps(conn, dest);
  SC.renderSheet();
  const text = (e: FEl | null) => (e ? e.textContent.trim() : '');
  return journeyEl.querySelectorAll('.tl-name, .lad-name, .quiet-line, .walk-sum strong').flatMap((e: FEl) => {
    const c = e.classList;
    if (c.contains('lad-name'))
      return [
        `ladder ${text(e)}${e.parentNode!.querySelector('.tl-via') ? ` | ${text(e.parentNode!.querySelector('.tl-via'))}` : ''}`,
      ];
    if (c.contains('quiet-line')) return text(e).startsWith('Via') ? [text(e)] : [];
    if (!c.contains('tl-name')) return [text(e)];
    const note = e
      .querySelectorAll('small')
      .filter((x: FEl) => !x.classList.contains('tl-cue'))
      .map(text)
      .filter(Boolean);
    return [[text(e.querySelector('strong')) || text(e).replace(/ Via$/, ''), ...note].join(' | ')];
  });
}
const change = (a = Q.hb11, b = Q.hb41) => [
  ride('S1', Q.thun, 0, a, 20, [Q.olten]),
  walk(WalkKind.TRANSFER, a, b, 20, 3),
  ride('S12', b, 60, Q.uster, 80),
];
const hb = (stayS = 0, next?: Via) => via('Zürich HB', at(40, 0), 'hb', stayS, next);
const times = (list: string[], name: string) => list.filter((x) => x.includes(name) && !x.startsWith('Walk to')).length;

group('One row for a via where the trip changes anyway');
await testAsync('the station one gets off at: its own row says "Via", and there is no other', async () => {
  deepEq(await rows(change(), hb()), ['Thun', 'Zürich HB | Via', 'Change to Platform 41/42', 'Zürich HB', 'Uster']);
  deepEq(await rows(change(), hb(1800)), [
    'Thun',
    'Zürich HB | Via · Stay 30 min',
    'Change to Platform 41/42',
    'Zürich HB',
    'Uster',
  ]);
  deepEq(await rows(change(), null), ['Thun', 'Zürich HB', 'Change to Platform 41/42', 'Zürich HB', 'Uster']);
});
await testAsync('the stop the change walks to: the row where the next ride is boarded', async () => {
  const got = await rows(change(Q.quai, Q.hb41), hb(1800));
  deepEq([got[1], got[3]], ['Zürich, Bahnhofquai/HB', 'Zürich HB | Via · Stay 30 min']);
});
await testAsync('two vias at the one change, each on its own row', async () => {
  const got = await rows(change(Q.quai, Q.hb41), via('Zürich, Bahnhofquai/HB', at(-120, 60), 'quai', 600, hb(1200)));
  deepEq(
    [got[1], got[3], times(got, 'HB')],
    ['Zürich, Bahnhofquai/HB | Via · Stay 10 min', 'Zürich HB | Via · Stay 20 min', 2],
  );
});
await testAsync(
  'the station by another name: the trams before it, with the walk there and back told as before',
  async () => {
    const square = via('Zürich, Bahnhofplatz/HB', at(60, -80), 'platz', 1800);
    const got = await rows(
      [
        ride('S1', Q.thun, 0, Q.hb11, 20),
        walk(WalkKind.TO_VIA, Q.hb11, square, 20, 2),
        walk(WalkKind.FROM_VIA, square, Q.hb41, 52, 3),
        ride('S12', Q.hb41, 60, Q.uster, 80),
      ],
      square,
    );
    deepEq(got, [
      'Thun',
      'Zürich HB | Via · Stay 30 min',
      'Walk to Zürich, Bahnhofplatz/HB',
      'Walk to Platform 41/42',
      'Zürich HB',
      'Uster',
    ]);
  },
);
await testAsync('the first stop, and the last', async () => {
  const legs = [walk(WalkKind.ACCESS, HOME, Q.thun, -5, 4), ...change()];
  eq((await rows(legs, via('Thun', at(-9000, 0), 'thun')))[2], 'Thun | Via');
  const last = await rows(legs, via('Uster', at(20000, 0), 'uster'));
  deepEq([last.at(-1), times(last, 'Uster')], ['Uster | Via', 1]);
});
await testAsync('a change that works at several stops says it at the planned one', async () => {
  const stops = [Q.olten, Q.hb11].map((q, k) =>
    create(ChangeStopSchema, {
      alight: { seq: k ? 9 : 2, quay: q, arr: T + (k ? 20 : 5) * 60 },
      board: { seq: k + 1, quay: q, dep: T + (k ? 25 : 12) * 60 },
      walkS: 0,
      spareS: 300,
      planned: !!k,
    }),
  );
  const got = await rows(
    [ride('S1', Q.thun, 0, Q.hb11, 20, [Q.olten], stops), ride('S12', Q.hb11, 25, Q.uster, 80)],
    hb(),
  );
  deepEq(
    [got.filter((x) => x.startsWith('ladder')), times(got, 'Zürich HB')],
    [['ladder Olten', 'ladder Zürich HB | Via'], 1],
  );
});

group('Under way with several vias');
interface LiveStep {
  type: string;
  t1: number;
  s: { legs: { tripId: string }[]; stops: { quay: Quay }[] };
  stops: LngLat[];
  stopIdx: number[];
  path: LngLat[];
  pathIdx?: number[];
}
const LINE = [Q.thun, Q.olten, Q.kreis, Q.hb11],
  seqOf = (q: Quay) => LINE.indexOf(q) + 1;
const live = async (over: Quay[], v: Via, path?: Quay[]) => {
  const leg = ride('S1', Q.thun, 0, Q.hb11, 20, over),
    value = leg.kind.value as RideLeg;
  for (const c of [value.from!, ...value.intermediate, value.to!]) c.seq = seqOf(c.quay!);
  if (path)
    Object.assign(value, {
      path: pathOf(path.map(posOf)),
      pathAt: [Q.thun, ...over, Q.hb11].map((q) => path.indexOf(q)),
    });
  await rows([leg, ride('S12', Q.hb41, 60, Q.uster, 80)], v);
  const steps = S.journey.steps as LiveStep[];
  return { steps, st: steps.find((x) => x.type === 'ride')! };
};
const trip = (id: string, over: Quay[], late: number, path?: Quay[]) => {
  const calls = [Q.thun, ...over, Q.hb11];
  return create(TripSchema, {
    tripId: id,
    serviceDate: '2026-12-28',
    line: { name: 'S1', category: 'S', mode: Mode.RAIL, operator: 'SBB' },
    headsign: 'x',
    live: LiveState.PREDICTED,
    calls: calls.map((q) => {
      const t = T + (q === Q.hb11 ? 20 : seqOf(q)) * 60 + late;
      return { seq: seqOf(q), quay: q, arr: t, dep: t };
    }),
    ...(path && {
      path: pathOf(path.map(posOf)),
      pathAt: calls.map((q) => path.indexOf(q)),
    }),
  });
};
const both = via('Olten', at(-5000, 0), 'olten', 0, via('Zürich, Kreuzplatz', at(-2500, 0), 'kreis')),
  where = (steps: LiveStep[]) => [JS.viaStep(steps, 'st:olten', 2), JS.viaStep(steps, 'st:kreis', 1)];
await testAsync(
  'another vehicle of the line: the vias stay at their stops, and its next times still come',
  async () => {
    const { steps, st } = await live([Q.olten, Q.kreis], both);
    const was = where(steps);
    deepEq(was, [
      { i: 0, k: 1 },
      { i: 0, k: 2 },
    ]);
    J.rideOn(st.s, trip('S1b', [Q.olten, Q.kreis], 120), Date.now());
    J.requay(steps, nothing);
    JS.applyLiveTimes(steps);
    deepEq([st.s.legs[0].tripId, st.t1, where(steps)], ['S1b', (T + 20 * 60 + 120) * 1000, was]);
    J.take(st.s, 0, { trips: [trip('S1b', [Q.olten, Q.kreis], 300)], realtime: true }, Date.now());
    JS.applyLiveTimes(steps);
    deepEq([st.t1, where(steps)], [(T + 20 * 60 + 300) * 1000, was], 'a refresh after it');
  },
);
await testAsync('a stop it makes after all: each point is of its own stop, with the way as it was', async () => {
  for (const path of [LINE, undefined]) {
    const { steps, st } = await live([Q.kreis], via('Zürich, Kreuzplatz', at(-2500, 0), 'kreis'), path);
    JS.stopKms(st);
    let calls = 0;
    J.take(st.s, 0, { trips: [trip('S1', [Q.olten, Q.kreis], 0, path)], realtime: true }, 0);
    J.requay(steps, () => calls++);
    JS.applyLiveTimes(steps);
    eq(calls, 1);
    deepEq(st.s.stops.map((c) => c.quay.stationName).slice(1, 3), ['Olten', 'Zürich, Kreuzplatz']);
    deepEq([st.stops, st.stopIdx], [LINE.map(posOf), [0, 1, 2, 3]]);
    const kms = JS.stopKms(st).map((km) => Math.round(km * 10) / 10);
    deepEq(kms, [0, 4, 6.5, 9]);
    deepEq(JS.viaStep(steps, 'st:kreis'), { i: 0, k: 2 });
    J.requay(steps, () => calls++);
    eq(calls, 1, 'nothing more has moved');
  }
});

group('A row or a mark of its own where that makes sense');
await testAsync('reached on foot: the place has its row', async () => {
  const lunch = via('Lunch', at(300, 0), '', 900);
  const got = await rows(
    [
      ride('S1', Q.thun, 0, Q.hb11, 20),
      walk(WalkKind.TO_VIA, Q.hb11, lunch, 20, 5),
      walk(WalkKind.FROM_VIA, lunch, Q.hb41, 45, 5),
      ride('S12', Q.hb41, 60, Q.uster, 80),
    ],
    lunch,
  );
  deepEq(got, [
    'Thun',
    'Zürich HB',
    'Walk to Lunch',
    'Lunch | Via · stay at least 15 min',
    'Walk to Platform 41/42',
    'Zürich HB',
    'Uster',
  ]);
});
await testAsync('a stop beside the station that is another one keeps its row', async () => {
  const other = via('Zürich, Löwenplatz', at(100, -100), 'loewen');
  const got = await rows(
    [
      ride('S1', Q.thun, 0, Q.hb11, 20),
      walk(WalkKind.TO_VIA, Q.hb11, other, 20, 5),
      walk(WalkKind.FROM_VIA, other, Q.hb41, 45, 5),
      ride('S12', Q.hb41, 60, Q.uster, 80),
    ],
    other,
  );
  eq(got[3], 'Zürich, Löwenplatz | Via');
});
await testAsync('ridden through: a line under the ride, or its stop once those are open, not both', async () => {
  const olten = via('Olten', at(-5000, 0), 'olten'),
    shut = await rows(change(), olten);
  deepEq([shut.filter((x) => x.includes('Olten')).length, shut[1].startsWith('Via')], [1, true]);
  SH.openStops.add(0);
  deepEq(
    (await rows(change(), olten)).filter((x) => x.includes('Olten')),
    ['Olten | Via'],
  );
  SH.openStops.clear();
});
await testAsync('the start or the destination itself: said on its row', async () => {
  const garden = via('Garden', at(-9100, 0), '', 600),
    legs = [
      walk(WalkKind.FROM_VIA, garden, Q.thun, 10, 4),
      ride('S1', Q.thun, 20, Q.uster, 80),
      walk(WalkKind.EGRESS, Q.uster, END, 80, 3),
    ];
  deepEq((await rows(legs, garden, 'Office', 'Garden')).slice(0, 2), [
    'Garden | Via · Stay 10 min',
    'Walk to Platform 1',
  ]);
  const office = via('Office', at(20100, 0)),
    to = [ride('S1', Q.thun, 20, Q.uster, 80), walk(WalkKind.TO_VIA, Q.uster, office, 80, 3)];
  deepEq((await rows([...to, walk(WalkKind.FROM_VIA, office, office, 83, 1)], office, 'Office')).slice(-3), [
    'Walk to Office',
    'Walk to Office',
    'Office | Via',
  ]);
  deepEq(
    (await rows(to, office, 'Office')).slice(-2),
    ['Walk to Office', 'Office | Via'],
    'no row of the destination: its own',
  );
});

group('What is one station');
test('its main stop, the forecourt and the trams beside it; no other stop, no town, nothing far off', () => {
  const p = (title: string, m = 0, id = title): End => ({
    title,
    lngLat: at(m, 0),
    ...(id && { kanteId: `st:${id}` }),
  });
  for (const [a, b] of [
    ['Zürich HB', 'Zürich, Bahnhofplatz/HB'],
    ['Zürich HB', 'Zürich, Sihlquai/HB'],
    ['Bern', 'Bern, Bahnhof'],
    ['Basel SBB', 'Basel, Bahnhof SBB'],
    ['Genève', 'Genève, gare Cornavin'],
    ['Lugano', 'Lugano, Stazione'],
    ['Zürich Stadelhofen', 'Zürich, Bahnhof Stadelhofen'],
  ])
    deepEq(V.placeNames([p(a), p(b, 200)]), [a], `${a} / ${b}`);
  for (const [a, b, m] of [
    ['Zürich HB', 'Zürich, Löwenplatz', 100],
    ['Bern', 'Bern, Bärenplatz', 250],
    ['Bern', 'Bern, Bahnhof', 400],
    ['Zürich HB', 'Zürich Stadelhofen', 100],
    ['Basel SBB', 'Basel Bad Bf', 100],
  ] as const)
    deepEq(V.placeNames([p(a), p(b, m)]), [a, b], `${a} / ${b}`);
  eq(V.placeNames([p('Olten'), p('Olten', 100, '')]).length, 2, 'the town');
  deepEq(V.placeNames([p('Thun'), p('Zürich HB'), p('Zürich, Bahnhofquai/HB', 150)]), ['Thun', 'Zürich HB']);
  deepEq(V.placeNames([p('Thun'), p('Zürich HB'), p('Thun')]), ['Thun', 'Zürich HB', 'Thun']);
});
finish('via_row');
