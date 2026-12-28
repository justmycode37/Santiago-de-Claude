// A change with too little time is missed only if it does not fit the engine's own walk either, by a minute, or at another platform, or for a
// traveller who is on another way or late. Else it is tight: only our own model's walk takes longer (`isAsPlanned`, `spareLevel` in apps/web/src/app/journey-notes.ts, JourneyNotes.swift). Asked of everything that says it:
// the notes, the step, the sheet, the list's rows, Now, and the live line with its "Replan".
//   node --experimental-test-module-mocks apps/web/tests/test_planned_change.mts
import { create } from '@bufbuild/protobuf';
import { LiveState, Mode, WalkKind, coord, type Leg, type Quay } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, RideLegSchema } from '../src/gen/kante/v1/engine_pb.js';
import { SRC_URL, assert, eq, finish, group, loadMod, nothing, testAsync } from './test-util.mts';
import { FEl, setupTranslateDom } from './test_translate_sweep.mts';
import { installSheetMocks, mkQuay, mkWalkLeg } from './test_translate_names.mts';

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
      recentFixes: () => [],
      headingOf: () => null,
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
  '../toast.ts': { showToast: nothing, hideToast: nothing, appSettingsAction: () => null },
  '../engine.ts': {
    KANTE: {
      base: '',
      available: () => true,
      has: () => true,
      uicOf: () => null,
      failure: () => null,
      plan: async () => planned,
      walk: () => new Promise(nothing),
    },
  },
  '../station3d.ts': {
    Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing },
    indoor: { nav: null },
    stationRouter: () => ({ route: () => null, toLngLat: nothing }),
  },
  '../shell/trip.ts': { openJourney: nothing },
});
type Step = { type: string; walkS?: number; reroute?: object; got?: object; seen?: number };
type Conn = { parts: { type: string }[] };
type Stop = { arr?: number; dep?: number; aimedArr?: number; aimedDep?: number; live: boolean; plannedLabel?: string };
type JourneyRide = { type: string; from: Stop; to: Stop };
const G: { lengthKm(cs: LngLat[]): number } = await loadMod('geo.ts', SRC_URL);
const J: { plans(from: LngLat, dest: { lngLat: LngLat }): Promise<{ best: Conn } | null> } = (
  await loadMod('engine-journey.ts', SRC_URL)
).KanteJourney;
const S: { journey: Record<string, unknown>; tracking: { track: object | null; geoVersion: number } } =
  await loadMod('state.ts');
const JS: {
  buildSteps(c: Conn, title: string): Step[];
  spareOf(st: Step): { s: number; level: string };
  applyLiveTimes(steps: Step[]): void;
} = await loadMod('journey-steps.ts');
const N: { changeSpares(c: Conn): { level: string }[] } = await loadMod('journey-notes.ts');
const SC: { renderSheet(): void; connBroken(c: Conn): boolean } = await loadMod('sheet-content.ts');
const LL: { liveParts(now: number): { kind: string; parts: unknown[]; replan?: boolean } | null } =
  await loadMod('live-line.ts');
const ROW: { connectionRow(c: Conn, now: number): FEl } = await loadMod('shell/search-row.ts', SRC_URL);
const NOW: { optionOf(c: Conn): object | null } = await loadMod('shell/now-option.ts', SRC_URL);

const T = Math.floor(Date.now() / 60000) * 60 + 1800;
let clock = (T - 60) * 1000;
Date.now = () => clock;
const ROOM_S = 180,
  ENGINE_S = 180,
  WALK_S = 191; // Zürich HB 41/42 to 14, 28 December 2026: the engine's walk, and the one through the station model
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number, lateS = 0): Leg =>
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
        from: { seq: 1, quay: a, dep: dep + lateS, aimedDep: dep, live: !!lateS },
        to: { seq: 2, quay: b, arr: arr + lateS, aimedArr: arr, live: !!lateS },
      }),
    },
  });
/** The journey, and what each of those who are asked says of its change. `engineS` null: the engine has no walk for it; `lateS`: the second
 *  train's delay as it is planned, `firstLateS` the first one's. */
async function journey(roomS = ROOM_S, engineS: number | null = ENGINE_S, lateS = 0, firstLateS = 0) {
  clock = (T - 60) * 1000;
  S.journey.via = null;
  const q41 = mkQuay('q41', HB, 'Zürich HB', '41/42'),
    q14 = mkQuay('q14', at(150, 0), 'Zürich HB', '14'),
    dep = T + roomS;
  const walk =
    engineS == null
      ? []
      : [
          mkWalkLeg(
            G.lengthKm,
            WalkKind.TRANSFER,
            [HB, at(150, 0)],
            { name: 'Zürich HB', pos: coord(HB), quay: q41 },
            { name: 'Zürich HB', pos: coord(at(150, 0)), quay: q14 },
            T + firstLateS,
            engineS,
          ),
        ];
  planned = create(PlanResponseSchema, {
    journeys: [
      {
        id: 'j',
        dep: T - 900,
        arr: dep + 900,
        durationS: roomS + 1800,
        transfers: 1,
        walkS: engineS ?? 0,
        walkM: 150,
        legs: [
          ride('S2', mkQuay('a', at(-9000, 0), 'Zürich Oerlikon', '1'), T - 900, q41, T, firstLateS),
          ...walk,
          ride('S9', q14, dep, mkQuay('b', at(20000, 0), 'Uster', '2'), dep + 900, lateS),
        ],
      },
    ],
  });
  const conn = (await J.plans(HB, { lngLat: at(20000, 0) }))!.best,
    [first, second] = conn.parts.filter((p) => p.type === 'ride') as JourneyRide[];
  const says = (where: Partial<Step> = {}, before: Partial<Step> = {}) => {
    const steps = JS.buildSteps(conn, 'Uster'),
      st = steps.find((x) => x.type === 'change')!;
    Object.assign(st, { walkS: WALK_S });
    JS.applyLiveTimes(steps);
    Object.assign(st, where);
    Object.assign(steps.find((x) => x.type === 'ride')!, before);
    Object.assign(S.journey, {
      conn,
      steps,
      step: 0,
      overview: true,
      list: false,
      dest: { title: 'Uster', lngLat: at(20000, 0) },
      options: { list: [conn], best: conn },
    });
    S.tracking.track = null;
    S.tracking.geoVersion++;
    const line = LL.liveParts(clock),
      row = ROW.connectionRow(conn, clock);
    SC.renderSheet();
    return {
      s: Math.round(JS.spareOf(st).s),
      step: JS.spareOf(st).level,
      note: N.changeSpares(conn)[0].level,
      row: row
        .querySelectorAll('.jt-flag')
        .map((e) => e.textContent)
        .join(),
      sheet: journeyEl
        .querySelectorAll('.spare')
        .map((e) => e.textContent)
        .join(),
      broken: SC.connBroken(conn),
      now: !!NOW.optionOf(conn),
      line: line?.kind === 'off' ? line.parts.map(String).join('') : '',
      replan: !!line?.replan,
    };
  };
  return { first, second, says, conn };
}
type Said = ReturnType<Awaited<ReturnType<typeof journey>>['says']>;
/** Everyone says the same; Now and the notes have the engine's walk, not the model's: with that one the change just works, and where the traveller is they do not know. */
function isTight(got: Said, s: number, what: string) {
  eq(
    JSON.stringify(got),
    JSON.stringify({
      s,
      step: 'tight',
      note: 'tight',
      row: 'Tight connection',
      sheet: s < 0 ? 'Tight connection' : got.sheet,
      broken: false,
      now: true,
      line: '',
      replan: false,
    }),
    what,
  );
}
function isMissed(got: Said, s: number, what: string, byTrains = true) {
  const { line, sheet, note, now, ...rest } = got;
  eq(
    JSON.stringify(rest),
    JSON.stringify({ s, step: 'missed', row: 'Missed connection', broken: true, replan: true }),
    what,
  );
  assert(
    line.startsWith('Not enough time to change') && sheet.startsWith('Missed change'),
    `${what}: ${line} | ${sheet}`,
  );
  if (byTrains) eq(`${note} ${now}`, 'missed false', what);
}
const heard = (r: JourneyRide, which: 'arr' | 'dep', s: number) => {
  const c = which === 'arr' ? r.to : r.from;
  c[which] = c[which === 'arr' ? 'aimedArr' : 'aimedDep']! + s;
  c.live = true;
};

group("A change with too little time: tight while the engine's own walk fits it, else missed");
await testAsync('a fallback row still warns about a missed change without recommending it', async () => {
  const j = await journey();
  const row = (lessWalking: boolean) => {
    j.says();
    S.journey.options = { best: j.conn, list: [j.conn], request: { choose: { windowS: 600, lessWalking } } };
    return ROW.connectionRow(j.conn, clock).textContent;
  };
  assert(row(false).includes('Fastest'));
  assert(row(true).includes('Recommended'));
  heard(j.first, 'arr', 180);
  for (const preferred of [false, true]) {
    const text = row(preferred);
    assert(text.includes('Missed connection') && !/Recommended|Fastest/.test(text));
  }
});
await testAsync(
  'Zürich HB 41/42 to 14, 180 s for a walk of 191 s: tight, with nothing heard, both on time, both as late',
  async () => {
    isTight((await journey()).says(), -11, 'nothing heard');
    for (const late of [0, 240]) {
      const j = await journey();
      heard(j.first, 'arr', late);
      heard(j.second, 'dep', late);
      isTight(j.says(), -11, `both ${late} s late`);
    }
    const j = await journey();
    heard(j.first, 'arr', 0);
    isTight(j.says(), -11, 'one of them on time');
    heard(j.second, 'dep', 60);
    isTight(j.says(), 49, 'more time than planned');
  },
);
await testAsync(
  "some seconds less than planned are no other change: tight up to a minute less than the engine's walk takes",
  async () => {
    for (const s of [1, 5, 30, 59]) {
      let j = await journey();
      heard(j.first, 'arr', s);
      isTight(j.says(), -11 - s, `the first train ${s} s late`);
      j = await journey();
      heard(j.second, 'dep', -s);
      isTight(j.says(), -11 - s, `the second one ${s} s early`);
    }
    const j = await journey(ROOM_S, 120); // (the engine's walk has a minute to spare)
    heard(j.first, 'arr', 5);
    isTight(j.says(), -16, 'walk of 120 s, 175 s for it');
    heard(j.first, 'arr', 119);
    eq(j.says().step, 'tight', '61 s for it');
    heard(j.first, 'arr', 120);
    eq([j.says().step, j.says().broken].join(), 'missed,true', '60 s for it');
  },
);
await testAsync('offered with a delay known when it was planned, 180 s for a walk of 180 s: tight', async () => {
  const j = await journey(480, ENGINE_S, 0, 300);
  isTight(j.says(), -11, 'as it was offered');
  heard(j.first, 'arr', 360);
  isMissed(j.says(), -71, 'a minute later still');
});
await testAsync(
  "the next train leaves as the first one comes, or before: missed, however short the engine's walk is",
  async () => {
    for (const [late, step] of [
      [179, 'tight'],
      [180, 'missed'],
      [194, 'missed'],
    ] as const) {
      const j = await journey(ROOM_S, 45);
      heard(j.first, 'arr', late);
      const got = j.says();
      eq(
        [got.step, got.note, got.broken].join(),
        [step, step, step === 'missed'].join(),
        `${ROOM_S - late} s between them`,
      );
    }
  },
);
await testAsync('the first train a minute late, or the second a minute early: missed', async () => {
  for (const [who, which, s] of [
    ['first', 'arr', 60],
    ['second', 'dep', -60],
  ] as const) {
    const j = await journey();
    heard(j[who], which, s);
    isMissed(j.says(), -71, who);
  }
});
await testAsync('another platform than the planned one: missed; another sector of the same one is none', async () => {
  for (const [who, stop] of [
    ['first', 'to'],
    ['second', 'from'],
  ] as const) {
    const j = await journey(),
      c = (j[who] as Record<'from' | 'to', Stop>)[stop];
    c.plannedLabel = '7';
    eq(j.says().step, 'missed', who);
    assert(j.says().broken && j.says().replan, who);
    c.plannedLabel = who === 'first' ? '41/42' : '14A-C';
    isTight(j.says(), -11, `${who}, sector`);
  }
});
await testAsync('offered only as the second train was late, which then makes up time: missed (A)', async () => {
  const j = await journey(-120, ENGINE_S, 480); // (by the timetable it leaves two minutes before the first arrives)
  eq(j.says().step, 'ok', 'as it was offered: 360 s for the walk');
  heard(j.second, 'dep', 180);
  isMissed(j.says(), -131, 'a minute for a walk of three, though more than by the timetable');
});
await testAsync('the engine has no walk for it: our own counts, and it is missed', async () => {
  const j = await journey(ROOM_S, null),
    got = j.says();
  eq([got.s, got.step, got.broken, got.replan].join(), '-11,missed,true,true');
});
await testAsync(
  'the traveller on another way, four minutes from the platform a minute before the train leaves: missed, heard or not (B)',
  async () => {
    for (const isHeard of [true, false]) {
      const j = await journey();
      if (isHeard) heard(j.first, 'arr', 0), heard(j.second, 'dep', 0);
      clock = (T + ROOM_S - 60) * 1000;
      isMissed(j.says({ reroute: { eta: clock + 240000, sPerM: 0.75 } }), -180, `heard: ${isHeard}`, false);
    }
  },
);
await testAsync('a stay on the way: as planned it is tight, too late there it is missed', async () => {
  const j = await journey(ROOM_S + 600);
  S.journey.via = { title: 'Zürich HB', kanteId: 'st:q14', stayS: 600 };
  eq([j.says().s, j.says().step].join(), '-11,tight');
  const got = j.says({ got: { at: (T + 300) * 1000, ll: at(150, 0) } });
  eq([got.s, got.step, got.broken].join(), '-120,missed,true');
  // not there yet, on the way to it or still on the train: as late as it is by now
  const late = j.says({ seen: (T + 420) * 1000 });
  eq([late.s, late.step, late.broken, late.replan].join(), '-240,missed,true,true', 'still walking there');
  S.journey.via = { title: 'Zürich HB', kanteId: 'st:q41', stayS: 600 };
  eq([j.says().s, j.says().step].join(), '-11,tight', 'the stay before the walk');
  const riding = j.says({}, { seen: (T + 240) * 1000 });
  eq([riding.s, riding.step, riding.broken].join(), '-251,missed,true', 'the train not there yet');
  const short = await journey();
  S.journey.via = { title: 'Zürich HB', kanteId: 'st:q14', stayS: 600 };
  eq([short.says().s, short.says().step].join(), '-611,missed', 'the timetable has no time for the stay');
});
finish('planned_change');
