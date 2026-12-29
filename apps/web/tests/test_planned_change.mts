// A change with too little time for the walk as we measure it is missed only if the engine does not hold it for one that can be made as planned (engine/rust/crates/answer/src/said.rs),
// or for a traveller who is on another way or late. Else it is tight (engine/rust/crates/ways/src/change.rs). Asked of everything that says it:
// the notes, the step, the sheet, the list's rows, Now, and the live line with its "Replan".
//   node --experimental-test-module-mocks apps/web/tests/test_planned_change.mts
import { loadRules } from '../src/rules.ts';
import { create } from '@bufbuild/protobuf';
import { LiveState, Mode, WalkKind, coord, type Leg, type Quay } from '../src/kante-api.ts';
import { ChangeLevel, LegSchema, PlanResponseSchema, RideLegSchema } from '../src/gen/kante/v1/engine_pb.js';
import {
  SRC_URL,
  assert,
  chosen,
  eq,
  finish,
  group,
  loadMod,
  nothing,
  sayer,
  testAsync,
  withRules,
} from './test-util.mts';
withRules();
await testAsync('no invented transfer warning before the local rules arrive', async () => {
  const { measuredChange } = await loadMod('journey-notes.ts');
  eq(measuredChange(1800, 0, true).level, null);
});
await loadRules();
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
const N: { spareSaid(r: object): { s: number; level: string } | null } = await loadMod('journey-notes.ts');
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
const ride = (id: string, a: Quay, dep: number, b: Quay, arr: number): Leg =>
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
        from: { seq: 1, quay: a, dep, aimedDep: dep },
        to: { seq: 2, quay: b, arr, aimedArr: arr },
      }),
    },
  });
const sayIt = await sayer();
const SAID: { unsay(r: object): void } = await loadMod('said.ts', SRC_URL);
const SHEET: { quayOf(r: { s: object }, end: 'dep' | 'arr'): { planned: string | null } } = await loadMod('sheet.ts');
/** The engine's word for its change. `stands`: it can be made as planned. */
const change = (spareS: number, stands: boolean, stayS = 0) => {
  const level = spareS < 0 && !stands ? ChangeLevel.MISSED : spareS < 120 ? ChangeLevel.TIGHT : ChangeLevel.OK;
  return [{ level, spareS, stayS, missedOverS: stands ? undefined : spareS + ENGINE_S }];
};
/** The journey, and what each of those who are asked says of its change: the engine plans with `engineS` for the walk, and we measure WALK_S. */
async function journey(roomS = ROOM_S, engineS = ENGINE_S, stayS = 0) {
  clock = (T - 60) * 1000;
  S.journey.via = null;
  const q41 = mkQuay('q41', HB, 'Zürich HB', '41/42'),
    q14 = mkQuay('q14', at(150, 0), 'Zürich HB', '14'),
    dep = T + roomS;
  const walk = mkWalkLeg(
    G.lengthKm,
    WalkKind.TRANSFER,
    [HB, at(150, 0)],
    { name: 'Zürich HB', pos: coord(HB), quay: q41 },
    { name: 'Zürich HB', pos: coord(at(150, 0)), quay: q14 },
    T,
    engineS,
  );
  planned = create(PlanResponseSchema, {
    journeys: [
      {
        id: 'j',
        dep: T - 900,
        arr: dep + 900,
        durationS: roomS + 1800,
        transfers: 1,
        walkS: engineS,
        walkM: 150,
        legs: [
          ride('S2', mkQuay('a', at(-9000, 0), 'Zürich Oerlikon', '1'), T - 900, q41, T),
          walk,
          ride('S9', q14, dep, mkQuay('b', at(20000, 0), 'Uster', '2'), dep + 900),
        ],
      },
    ],
  });
  const conn = (await J.plans(HB, { lngLat: at(20000, 0) }))!.best,
    [first, second] = conn.parts.filter((p) => p.type === 'ride') as JourneyRide[];
  sayIt(conn, {}, [], change(roomS - engineS - stayS, true, stayS));
  /** Its trains run so much later than planned now, and the engine says so with it. */
  const news = (firstS: number, secondS: number, stands: boolean) => {
    heard(first, 'arr', firstS);
    heard(second, 'dep', secondS);
    sayIt(conn, {}, [], change(roomS + secondS - firstS - engineS - stayS, stands, stayS));
  };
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
      note: N.spareSaid(second)?.level,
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
  return { conn, news, says, unsay: () => SAID.unsay(second) };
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

group('A change with too little time: tight while the engine holds it for one that can be made, else missed');
await testAsync('shared and missed journeys do not get a recommendation badge', async () => {
  const j = await journey();
  const row = (lessWalking: boolean, shared = false) => {
    j.says();
    S.journey.options = {
      best: j.conn,
      shared: shared ? j.conn : null,
      list: [j.conn],
      request: { choose: { windowS: 600, lessWalking } },
    };
    return ROW.connectionRow(j.conn, clock).textContent;
  };
  assert(row(false).includes('Fastest'));
  assert(row(true).includes('Recommended'));
  assert(!row(false, true).includes('Fastest'));
  assert(!row(true, true).includes('Recommended'));
  j.news(60, 0, false);
  for (const preferred of [false, true]) {
    const text = row(preferred);
    assert(text.includes('Missed connection') && !/Recommended|Fastest/.test(text));
  }
});
await testAsync(
  'Zürich HB 41/42 to 14, 180 s for a walk of 191 s: tight, as planned and by the live times',
  async () => {
    const j = await journey();
    isTight(j.says(), -11, 'nothing heard');
    j.news(240, 240, true);
    isTight(j.says(), -11, 'both 4 min late');
    j.news(30, 0, true);
    isTight(j.says(), -41, 'the first train 30 s late, and the engine says that it stands');
    j.news(0, 60, true);
    isTight(j.says(), 49, 'more time than planned');
  },
);
await testAsync('the engine says that it is missed: so does everyone', async () => {
  const j = await journey();
  j.news(60, 0, false);
  isMissed(j.says(), -71, 'the first train a minute late');
  j.news(0, -60, false);
  isMissed(j.says(), -71, 'the second one a minute early');
});
await testAsync(
  'time enough for the engine, but it is not as planned: our own walk counts, and it is missed',
  async () => {
    const j = await journey(ROOM_S, 170);
    j.news(0, 0, false);
    const got = j.says();
    eq([got.s, got.step, got.broken, got.replan].join(), '-11,missed,true,true');
  },
);
await testAsync(
  'nothing said yet, as just after taking another train: missed only when it has left before',
  async () => {
    const j = await journey();
    j.unsay();
    let got = j.says();
    eq([got.s, got.step, got.broken, got.replan].join(), '-11,tight,false,false');
    j.news(ROOM_S + 60, 0, true);
    j.unsay();
    got = j.says();
    eq([got.step, got.broken].join(), 'missed,true');
    // (with a stay on the way too: 780 s between the trains, 600 to stay)
    for (const [late, step] of [
      [300, 'tight'],
      [ROOM_S + 601, 'missed'],
    ] as const) {
      const stay = await journey(ROOM_S + 600, ENGINE_S, 600);
      S.journey.via = { title: 'Zürich HB', kanteId: 'st:q14', stayS: 600 };
      stay.news(late, 0, true);
      stay.unsay();
      eq(stay.says().step, step, `${late} s late`);
    }
  },
);
await testAsync('by the engine’s own walk it is what the engine says', async () => {
  const j = await journey(),
    own = (st: { s: number; step: string }) => [st.s, st.step].join();
  eq(own(j.says({ walkS: ENGINE_S })), '0,tight');
  sayIt(j.conn, {}, [], [{ ...change(0, true)[0], stationWalk: { durationS: WALK_S, spareS: -11 } }]);
  eq(own(j.says({ walkS: ENGINE_S })), '-11,tight', 'show the measured spare while keeping the published limit');
  sayIt(j.conn, {}, [], [{ level: ChangeLevel.MISSED, spareS: 45, missedOverS: 100 }]);
  eq(own(j.says({ walkS: ENGINE_S })), '45,missed', 'and not what the times would make of it');
});
await testAsync('another platform is what the engine says is one', async () => {
  const { conn } = await journey(),
    [, second] = conn.parts.filter((p) => p.type === 'ride') as unknown as JourneyRide[],
    planned = () => SHEET.quayOf({ s: second }, 'dep').planned;
  second.from.plannedLabel = 'Gleis 14';
  eq(planned(), null, 'only written in another way');
  sayIt(conn, {}, [{}, { board: { movedFrom: '9' } }]);
  eq(planned(), '9');
});
await testAsync(
  'the traveller on another way, four minutes from the platform a minute before the train leaves: missed, heard or not',
  async () => {
    for (const isHeard of [true, false]) {
      const j = await journey();
      if (isHeard) j.news(0, 0, true);
      clock = (T + ROOM_S - 60) * 1000;
      isMissed(j.says({ reroute: { eta: clock + 240000, sPerM: 0.75 } }), -180, `heard: ${isHeard}`, false);
    }
  },
);
await testAsync('a stay on the way: as planned it is tight, too late there it is missed', async () => {
  const j = await journey(ROOM_S + 600, ENGINE_S, 600);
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
  const roomy = await journey(ROOM_S + 600, 150, 600);
  S.journey.via = { title: 'Zürich HB', kanteId: 'st:q41', stayS: 600 };
  eq(roomy.says({}, { seen: (T + 30) * 1000 }).step, 'tight', "seen 30 s late: the engine's own walk still fits");
  eq(roomy.says({}, { seen: (T + 31) * 1000 }).step, 'missed', 'and then no more');
  const measured = { durationS: WALK_S, spareS: -11 };
  sayIt(roomy.conn, {}, [], [{ ...change(30, true, 600)[0], tightOverS: 60, stationWalk: measured }]);
  const held = roomy.says({ walkS: 150 }, { seen: (T + 25) * 1000 });
  eq([held.s, held.step].join(), '-36,tight', 'observed delay uses the station walk and published allowance');
});
finish('planned_change');
