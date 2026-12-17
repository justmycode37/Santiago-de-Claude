// Engine journey & departure board tests: journey-notes, cancelled/missed filtering,
// onboard replanning, earlier/later paging & Less-outside, and KANTE_BOARD recent cache.
//
//   node --experimental-test-module-mocks tools/test_engine_journeys.mts
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  AlertKind, AlertSeverity, LiveState, Mode, QuayAccess, QuayNoun, QuayPrecision, WalkKind,
  coord, lls, pathOf, type Journey, type Leg, type Line, type PlanRequest, type PlanResponse,
  type RideLeg, type StopCall, type Walk,
} from '../src/kante-api.ts';
import {
  JourneyAlertSchema, JourneySchema, LegSchema, LineSchema, PlanResponseSchema,
  QuaySchema, RideLegSchema, StopCallSchema, TripSchema, WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import { SRC_URL, assert, deepEq, eq, fakeModule, finish, group, loadMod, testAsync } from './test-util.mts';

let prefs: Record<string, unknown> = {
  walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0, stepFree: false, modes: [], lessOutside: false,
};
let planHandler: (req: PlanRequest) => Promise<PlanResponse | null> = async () => null;
let depHandler: (req: { at: { case: string; value: string }; topUp?: number }) => Promise<unknown> =
  async () => ({ departures: [], quays: [] });
let engineFeatures = new Set<string>();

fakeModule('engine.ts', {
  KANTE: {
    available: () => true,
    stationIdOf: (uic: string | number) => `st:${uic}`,
    failure: () => null,
    has: (f: string) => engineFeatures.has(f),
    plan: (req: PlanRequest) => planHandler(req),
    departures: (req: { at: { case: string; value: string }; topUp?: number }) => depHandler(req),
  },
}, SRC_URL);
fakeModule('settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [] } }, SRC_URL);
fakeModule('outside.ts', {
  loadShelter: async () => {},
  outside: () => ({ cost: 0 }),
  pickLessOutside: (_: unknown, best: unknown) => best,
}, SRC_URL);

const N = await loadMod('journey-notes.ts');
const { KanteJourney, ridesOf } = await loadMod('engine-journey.ts', SRC_URL);
const { KANTE_BOARD } = await loadMod('engine-departures.ts', SRC_URL);

// ─── Journey notes & cancelled/missed list filtering ────────────────────────
group('Journey notes & list filtering');
await testAsync('rowNotes, changeSpares, cancelled/missed lists, alerts, walk features, rides & transferMarginS', async () => {
  const T = 1796025600;
  const quay = (name: string, k: number) => create(QuaySchema, {
    id: `q${k}`,
    stationId: `st${k}`,
    stationName: name,
    label: '',
    pos: coord([7.5, 46.8 + k * 0.01]),
    precision: QuayPrecision.EDGE,
    noun: QuayNoun.STOP,
  });
  const call = (name: string, k: number, arr?: number, dep?: number, extra: { onRequest?: boolean } = {}): StopCall =>
    create(StopCallSchema, { seq: k, quay: quay(name, k), arr, dep, ...extra });
  const line = (name: string, category: string, mode: Mode = Mode.RAIL): Line =>
    create(LineSchema, { name, category, mode, operator: 'X' });
  const ride = (
    ln: Line,
    headsign: string,
    from: StopCall,
    to: StopCall,
    extra: { cancelled?: boolean; headwayS?: number; stayOnBoard?: boolean; intermediate?: StopCall[] } = {},
  ): Leg => create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        line: ln, headsign, tripId: `${ln.name}-${from.seq}`, serviceDate: '2026-11-30',
        from, to, live: LiveState.TIMETABLE, ...extra,
      }),
    },
  });
  const walk = (kind: WalkKind, dep: number, durationS: number, extra: Record<string, unknown> = {}): Leg =>
    create(LegSchema, {
      kind: {
        case: 'walk',
        value: create(WalkSchema, {
          kind,
          dep,
          arr: dep + durationS,
          durationS,
          distanceM: durationS,
          from: { name: 'a', pos: coord([7.5, 46.8]) },
          to: { name: 'b', pos: coord([7.5, 46.81]) },
          stairsUp: 0,
          stairsDown: 0,
          lifts: 0,
          escalators: 0,
          stepFree: true,
          geometry: pathOf([[7.5, 46.8], [7.5, 46.81]]),
          levels: [{ level: 0 }, { level: 0 }],
          ...extra,
        }),
      },
    });
  const rv = (l: Leg) => l.kind.value as RideLeg;
  const wv = (l: Leg) => l.kind.value as Walk;
  type AlertInit = { severity: AlertSeverity; kind: AlertKind; leg?: number; text: string };
  const journey = (legs: Leg[], alerts: AlertInit[] = [], id = 'j'): Journey => {
    const f = legs[0].kind;
    const l = legs.at(-1)!.kind;
    const dep = f.case === 'ride' ? f.value.from!.dep! : (f.value as Walk).dep;
    const arr = l.case === 'ride' ? l.value.to!.arr! : (l.value as Walk).arr;
    return create(JourneySchema, {
      id, dep, arr, durationS: arr - dep,
      transfers: legs.filter((x) => x.kind.case === 'ride').length - 1,
      walkS: 0, walkM: 0, legs, alerts,
    });
  };
  const s44 = ride(line('S44', 'S'), 'Thun', call('Bern', 1, undefined, T + 600), call('Thurnen, Bahnhof', 2, T + 1500));
  const bus = ride(
    line('323', 'B', Mode.BUS), 'Schwarzenburg',
    call('Thurnen, Bahnhof', 3, undefined, T + 1620), call('Riggisberg', 4, T + 2400),
  );
  const change = walk(WalkKind.TRANSFER, T + 1500, 34, { officialMinS: 120, slackS: 86 });
  const plan = (journeys: Journey[], walkOnly?: Journey) => {
    planHandler = async () => create(PlanResponseSchema, { journeys, walkOnly, tookMs: 1, realtime: true });
  };
  const opts = async () => (await KanteJourney.plans([7.44, 46.95], { lngLat: [7.5, 46.84] }))!;
  const late = (c: StopCall, which: 'arr' | 'dep', s: number) => {
    if (which === 'dep') {
      c.aimedDep ??= c.dep;
      c.dep = c.aimedDep! + s;
    } else {
      c.aimedArr ??= c.arr;
      c.arr = c.aimedArr! + s;
    }
    c.live = true;
  };
  const { WARNING, SEVERE, INFO } = AlertSeverity;

  // rowNotes & live change spares
  plan([journey(
    [walk(WalkKind.ACCESS, T, 570), s44, change, bus],
    [{ severity: WARNING, kind: AlertKind.TIGHT_CHANGE, leg: 2, text: 'Tight change' }],
  )]);
  const j = (await opts()).best;
  assert(
    N.changeSpares(j)[0].s === 86 && N.rowNotes(j).flag === 'tight' && !N.rowNotes(j).alert
      && N.rowNotes(j, 2).flag === 'tight' && N.changeSpares(j, 2)[0].short,
    'tight flag',
  );
  const [train, coach] = j.parts.filter((p: { type: string }) => p.type === 'ride');
  late(coach.from, 'dep', 300);
  eq(N.rowNotes(j).flag, null);
  late(coach.from, 'dep', -60);
  late(train.to, 'arr', 60);
  eq(N.rowNotes(j).flag, 'missed');
  assert(
    N.rowNotes(j, 0, [{ s: 240, short: false }]).flag === null
      && N.rowNotes(j, 0, [{ s: 90, short: false }, { s: 600, short: false }]).flag === 'tight',
    'sheet spares override',
  );

  const jAl = journey([s44, change, bus], [
    { severity: INFO, kind: AlertKind.DELAY, leg: 0, text: 'delay' },
    { severity: WARNING, kind: AlertKind.PLATFORM_CHANGE, leg: 2, text: 'Bay B' },
    { severity: SEVERE, kind: AlertKind.CANCELLED, leg: 2, text: 'cancelled' },
  ]);
  eq(N.rowNotes({ ...jAl, parts: [] }).alert?.kind, AlertKind.PLATFORM_CHANGE);
  const plat0 = journey([s44, change, bus], [{ severity: WARNING, kind: AlertKind.PLATFORM_CHANGE, leg: 0, text: 'pl 7' }]);
  assert(!N.rowNotes({ ...plat0, parts: [] }).alert, 'leg 0 platform ignored');
  assert(!N.rowNotes({ ...journey([s44]), parts: [] }).alert, 'no alerts');
  const egDoor = journey([s44, walk(WalkKind.EGRESS, T + 1500, 240)], [{ severity: WARNING, kind: AlertKind.OTHER, leg: 1, text: 'door' }]);
  assert(!N.rowNotes({ ...egDoor, parts: [] }).alert, 'egress ignored');
  eq(N.rowNotes({ ...journey([s44, change, bus], [{ severity: WARNING, kind: AlertKind.OTHER, leg: 1, text: 'change' }]), parts: [] }).alert?.leg, 1);

  // cancelled journeys in list
  const cancelled = journey(
    [ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + 360), call('Zürich HB', 9, T + 3900), { cancelled: true })],
    [{ severity: SEVERE, kind: AlertKind.CANCELLED, leg: 0, text: 'cancelled' }],
    'c',
  );
  const sound = journey(
    [ride(line('IR', 'IR'), 'Zürich HB', call('Bern', 1, undefined, T + 420), call('Zürich HB', 9, T + 4200))],
    [],
    's',
  );
  const later = journey(
    [ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + 2160), call('Zürich HB', 9, T + 5700))],
    [],
    'l',
  );
  const missed = journey([s44, change, bus], [{ severity: SEVERE, kind: AlertKind.MISSED_CONNECTION, leg: 1, text: 'missed' }], 'm');
  plan([cancelled, sound, later, missed]);
  const o = await opts();
  assert(
    o.list.map((x: { id: string }) => x.id).join() === 'c,s,l' && o.best.id === 's'
      && N.rowNotes(o.list[0]).cancelled && !N.rowNotes(o.list[1]).cancelled && N.rowNotes(o.list[0]).alert === null,
    'cancelled stays, missed dropped',
  );
  const fast = journey(
    [ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + 480), call('Zürich HB', 9, T + 3600), { cancelled: true })],
    [],
    'f',
  );
  plan([sound, fast]);
  eq((await opts()).list.map((x: { id: string }) => x.id).join(), 's,f');
  plan([cancelled]);
  eq((await opts()).best.id, 'c');
  const both = journey(cancelled.legs, [...cancelled.alerts, { severity: SEVERE, kind: AlertKind.MISSED_CONNECTION, leg: 0, text: 'm' }], 'b');
  plan([both, sound]);
  eq((await opts()).list.map((x: { id: string }) => x.id).join(), 'b,s');
  plan([cancelled], journey([walk(WalkKind.DIRECT, T, 4000)], [], 'w'));
  eq((await opts()).best.id, 'w');

  // topAlerts, walkAlerts, walkFeatures, rides & transferMarginS
  const unsure: AlertInit = { severity: WARNING, kind: AlertKind.OTHER, leg: 0, text: 'No step-free way' };
  const legs: Leg[] = [walk(WalkKind.ACCESS, T, 570), s44, change, bus];
  const jSh = journey(legs, [
    { severity: SEVERE, kind: AlertKind.CANCELLED, leg: 3, text: 'c' },
    { severity: INFO, kind: AlertKind.TIGHT_CHANGE, leg: 2, text: 'min' },
    { severity: WARNING, kind: AlertKind.TIGHT_CHANGE, leg: 2, text: 'tight' },
    { severity: INFO, kind: AlertKind.LONG_WALK, leg: 0, text: 'long' },
    unsure,
    { severity: WARNING, kind: AlertKind.OTHER, text: 'Whole journey' },
  ]);
  assert(
    N.topAlerts(jSh).map((a: { text: string }) => a.text).join(' | ') === 'Whole journey'
      && N.walkAlerts(jSh, [wv(legs[0])])[0]?.text === unsure.text
      && N.walkAlerts(jSh, [wv(legs[2])]).length === 0
      && N.topAlerts(journey([s44])).length === 0,
    'sheet alerts',
  );

  const stairsFacts = N.factsOf(wv(walk(WalkKind.TRANSFER, T, 122, { stairsUp: 30, stairsDown: 42, stepFree: false })));
  eq(N.walkFeatures([{ facts: stairsFacts }], false).text.join(', '), '30 steps up, 42 steps down');
  const lf = N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.TRANSFER, T, 437, { lifts: 1, escalators: 2 }))) }], false);
  assert(lf.text.join(', ') === '2 escalators, lift' && lf.stepFree, 'lift stepFree');

  const fl = N.factsOf(wv(walk(WalkKind.ACCESS, T, 300)));
  assert(
    !N.walkFeatures([{ facts: fl }], false).stepFree
      && N.walkFeatures([{ facts: fl }], true).stepFree
      && !N.walkFeatures([{ facts: fl }, {}], true).stepFree
      && !N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.ACCESS, T, 300, { approximate: true }))) }], true).stepFree
      && !N.walkFeatures([{ approxTo: 3, facts: fl }], true).stepFree,
    'stepFree checks',
  );
  assert(
    KanteJourney.routed(wv(walk(WalkKind.TRANSFER, T, 122, { stairsUp: 30 })))!.facts!.stairsUp === 30
      && KanteJourney.routed(wv(walk(WalkKind.ACCESS, T, 300, { approximate: true })))!.facts!.approximate,
    'routed facts',
  );
  assert(
    N.stepFreeUnknown([{ approxTo: 3 }], true) && N.stepFreeUnknown([{ approx: true }], true)
      && !N.stepFreeUnknown([{ approxTo: 3 }], false) && !N.stepFreeUnknown([{}], true),
    'stepFreeUnknown',
  );
  assert(
    N.officialShort(300, 420) === 'Shorter than the official 7 min change time here'
      && N.officialShort(420, 420) === '' && N.officialShort(300, undefined) === '',
    'officialShort',
  );
  assert(
    N.earlyText(T * 1000, (T + 200) * 1000) === 'to be there 3 min early'
      && N.earlyText(T * 1000, (T + 30) * 1000) === '',
    'earlyText',
  );

  const funi = rv(ride(
    line('', 'FUN', Mode.FUNICULAR), 'Gurten Kulm',
    call('Wabern', 1, undefined, T), call('Gurten Kulm', 2, T + 300), { headwayS: 900 },
  ));
  eq(N.headwayText({ legs: [funi] }), 'Runs about every 15 min; times are approximate');
  eq(N.headwayText({ legs: [rv(s44)] }), '');

  const re1 = rv(ride(line('RE1', 'RE'), 'Bern', call('Frutigen', 1, undefined, T), call('Spiez', 2, T + 900)));
  const sameR = rv(ride(line('RE1', 'RE'), 'Bern', call('Spiez', 2, T + 900, T + 960), call('Bern', 3, T + 2700), { stayOnBoard: true }));
  const othR = rv(ride(line('RE2', 'RE'), 'Bern', call('Spiez', 2, T + 900, T + 960), call('Bern', 3, T + 2700), { stayOnBoard: true }));
  const lineName = (l: RideLeg) => l.line?.name || '';
  assert(N.continuesAs({ legs: [re1, sameR] }, lineName).length === 0 && N.continuesAs({ legs: [re1, othR] }, lineName)[0] === othR, 'continuesAs');
  assert(
    N.ACCESS[QuayAccess.AUTONOMOUS]!.text === 'Step-free boarding'
      && N.ACCESS[QuayAccess.AUTONOMOUS]!.ok && !N.ACCESS[QuayAccess.ASSISTED_ON_NOTICE]!.ok,
    'ACCESS',
  );
  const reqBus = ride(line('B', 'B', Mode.BUS), 'X', call('A', 1, undefined, T), call('C', 3, T + 600), {
    intermediate: [call('B', 2, T + 300, T + 300, { onRequest: true })],
  });
  plan([journey([reqBus])]);
  eq((await opts()).best.parts[0].stops[1].onRequest, true);

  const margin = (p: Record<string, unknown>) => {
    const w = prefs;
    prefs = { ...prefs, ...p };
    try { return KanteJourney.options().transferMarginS; }
    finally { prefs = w; }
  };
  for (const [p, want] of [
    [{}, 0],
    [{ walkKmh: 3 }, 60],
    [{ walkKmh: 4 }, 60],
    [{ stepFree: true }, 60],
    [{ wheelchair: true }, 60],
    [{ walkKmh: 3, extraChangeMin: 3 }, 180],
  ] as [Record<string, unknown>, number][]) eq(margin(p), want);
});

// ─── Onboard planning & paging ──────────────────────────────────────────────
group('Onboard planning, paging & board cache');
await testAsync('KanteJourney.onboard(), KanteJourney.more() & Less-outside second request', async () => {
  const now = Math.floor(Date.now() / 1000);
  const t0 = now - 300;
  const llK = (k: number): LngLat => [7.40 + k * 0.0066, 46.95];
  const callK = (k: number): StopCall => create(StopCallSchema, {
    seq: k,
    quay: create(QuaySchema, {
      id: `q${k}`, stationId: `st${k}`, stationName: `Stop ${k}`, pos: coord(llK(k)), precision: QuayPrecision.EDGE,
    }),
    arr: k ? t0 + k * 120 - 20 : undefined,
    dep: k < 5 ? t0 + k * 120 : undefined,
  });
  const path = Array.from({ length: 51 }, (_, k): LngLat => [7.40 + k * 0.00066, 46.95 + (k % 10 === 5 ? 0.0002 : 0)]);
  const trip = create(TripSchema, {
    tripId: 'bus10',
    serviceDate: '2026-11-27',
    line: { name: '10', category: 'B', mode: Mode.BUS, operator: 'X' },
    headsign: 'East',
    calls: [0, 1, 2, 3, 4, 5].map(callK),
    path: pathOf(path),
    pathAt: [0, 10, 20, 30, 40, 50],
    straightHops: [1, 4],
    live: LiveState.OBSERVED,
    liveInfo: { state: LiveState.OBSERVED },
  });
  const rLeg = (from: number, to: number, extra: Record<string, unknown> = {}): Leg => create(LegSchema, {
    kind: {
      case: 'ride',
      value: create(RideLegSchema, {
        line: trip.line,
        headsign: 'East',
        tripId: 'bus10',
        serviceDate: '2026-11-27',
        from: callK(from),
        to: callK(to),
        intermediate: Array.from({ length: Math.max(0, to - from - 1) }, (_, i) => callK(from + 1 + i)),
        path: pathOf(path.slice(from * 10, to * 10 + 1)),
        pathAt: Array.from({ length: to - from + 1 }, (_, i) => i * 10),
        onboard: true,
        live: LiveState.OBSERVED,
        ...extra,
      }),
    },
  });
  const eg = (dep: number): Leg => create(LegSchema, {
    kind: {
      case: 'walk',
      value: {
        kind: WalkKind.EGRESS,
        dep,
        arr: dep + 120,
        durationS: 120,
        distanceM: 150,
        from: { pos: coord([7.433, 46.95]) },
        to: { pos: coord([7.434, 46.951]) },
        geometry: pathOf([llK(5), [7.434, 46.951]]),
      },
    },
  });
  const jOf = (id: string, legs: Leg[], arr: number, alerts: MessageInitShape<typeof JourneyAlertSchema>[] = []): Journey =>
    create(JourneySchema, { id, dep: now, arr, durationS: arr - now, transfers: 0, walkS: 120, walkM: 150, legs, alerts });
  const dest = { lngLat: [7.434, 46.951] as LngLat };
  let sent: PlanRequest | null = null;
  let ans: PlanResponse | null = null;
  planHandler = async (b) => {
    sent = b;
    return ans;
  };
  const respond = (js: Journey[]) => {
    ans = create(PlanResponseSchema, { journeys: js, tookMs: 1, realtime: true });
  };
  const askedOb = () => (sent!.start.case === 'onboard' ? sent!.start.value : null)!;

  respond([jOf('a', [rLeg(3, 5), eg(t0 + 580)], t0 + 700)]);
  await KanteJourney.onboard(trip, Date.now(), 2, 3, dest);
  assert(askedOb().tripId === 'bus10' && askedOb().nextSeq === 3, 'onboard nextSeq');
  await KanteJourney.onboard(trip, Date.now(), 2, 1, dest);
  eq(askedOb().nextSeq, undefined);
  await KanteJourney.onboard(trip, Date.now(), 2, null, dest);
  eq(askedOb().nextSeq, undefined);

  const ob = (await KanteJourney.onboard(trip, 1234, 2, 3, dest))!;
  const r = ob.best.parts[0];
  assert(
    r.type === 'ride' && r.from.seq === 2 && r.to.seq === 5 && r.stops.length === 4 && lls(r.legs[0].path).length === 31
      && r.legs[0].pathAt.join() === '0,10,20,30' && r.legs[0].straightHops.join() === '2' && !!KanteJourney.ridePath(r)
      && ob.best.dep === t0 + 240 && ob.best.t0 === (t0 + 240) * 1000 && r.live[0].trip === trip && r.live[0].at === 1234
      && ob.list.length === 1 && !ob.earlier && !ob.later && !ob.walk,
    'onboard spliced',
  );

  respond([jOf('b', [rLeg(3, 3, { intermediate: [], path: '', pathAt: [] }), eg(t0 + 340)], t0 + 460)]);
  const ob2 = (await KanteJourney.onboard(trip, 1, 2, 3, dest))!.best.parts[0];
  assert(ob2.from.seq === 2 && ob2.to.seq === 3 && ob2.stops.length === 2, 'single-stop onboard');

  const badCases: Journey[][] = [
    [jOf('c', [rLeg(3, 5, { cancelled: true }), eg(t0 + 580)], t0 + 700)],
    [jOf('d', [rLeg(3, 5), eg(t0 + 580)], t0 + 700, [{ severity: AlertSeverity.SEVERE, kind: AlertKind.MISSED_CONNECTION, text: '' }])],
    [jOf('e', [rLeg(1, 2), eg(t0 + 220)], t0 + 340)],
    [jOf('f', [rLeg(3, 5, { tripId: 'other' }), eg(t0 + 580)], t0 + 700)],
  ];
  for (const js of badCases) {
    respond(js);
    eq(await KanteJourney.onboard(trip, 1, 2, 3, dest), null);
  }
  ans = null;
  eq(await KanteJourney.onboard(trip, 1, 2, 3, dest), null);

  // paging & Less-outside
  const D = 1795503600;
  const pj = (dep: number, arr: number, transfers: number, tId = `t${dep}`) => create(JourneySchema, {
    id: `${dep}-${arr}-${transfers}`,
    dep,
    arr,
    durationS: arr - dep,
    transfers,
    walkS: 0,
    walkM: 0,
    legs: [{
      kind: {
        case: 'ride',
        value: {
          line: { name: 'S1', mode: Mode.RAIL },
          headsign: 'B',
          tripId: tId,
          serviceDate: '2026-11-24',
          from: { quay: { stationName: 'A' }, dep, seq: 1 },
          to: { quay: { stationName: 'B' }, arr, seq: 2 },
        },
      },
    }],
  });
  const X = pj(D, D + 10800, 2);
  const Y = pj(D + 30, D + 12600, 1);
  const Z = pj(D + 9000, D + 13500, 0);
  const pg = (js: Journey[], earlier: string, later: string) =>
    create(PlanResponseSchema, { journeys: js, earlier, later });
  let pages: Record<string, PlanResponse> = {
    first: pg([X, Z], `e:${Z.dep - 60}`, `l:${Z.dep + 60}`),
    [`e:${Z.dep - 60}`]: pg([X, Y], `e:${X.dep - 60}`, `l:${Y.dep + 60}`),
  };
  const askedPg: string[] = [];
  planHandler = async (b) => {
    const k = b.options?.maxWalkMin === 8 ? 'closer' : b.page || 'first';
    askedPg.push(k);
    return pages[k];
  };
  prefs = { walkKmh: 4.7, extraChangeMin: 0, maxWalkMin: 20, modes: [], lessOutside: false };
  const ids = (list: { id: string }[]) => list.map((j) => j.id);

  const o1 = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null);
  deepEq(ids(o1.list), [X.id, Z.id]);
  assert(o1.earlier && o1.later, 'cursors');
  await KanteJourney.more(o1, 'earlier');
  eq(askedPg[1], `e:${Z.dep - 60}`);
  deepEq(ids(o1.list), [X.id, Y.id, Z.id]);

  const Z2 = pj(D + 9900, D + 14400, 0);
  const X2 = pj(X.dep + 30, X.arr + 30, 2, `t${D}`);
  pages = {
    first: pg([X, Z, Z2], `e:${Z.dep - 60}`, `l:${Z2.dep + 60}`),
    [`e:${Z.dep - 60}`]: pg([X2, Y], `e:${X2.dep - 60}`, `l:${Y.dep + 60}`),
  };
  const o2 = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null);
  await KanteJourney.more(o2, 'earlier');
  deepEq(ids(o2.list), [X2.id, Y.id, Z.id, Z2.id]);
  assert(!o2.list.some((j: { id: string }) => j.id === X.id), 'replaced delayed');

  prefs = { ...prefs, lessOutside: true };
  const W = pj(D + 600, D + 12960, 1);
  pages = { first: pg([X, Z], '', ''), closer: pg([W], '', '') };
  askedPg.length = 0;
  const o3 = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null, { rides: ridesOf(W) });
  assert(askedPg.includes('closer') && o3.shared?.id === W.id, 'Less outside finds shared');
  askedPg.length = 0;
  await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null, { rides: ridesOf(W), options: { maxWalkMin: 20 } });
  assert(!askedPg.includes('closer'), 'sender options skip closer');
});

await testAsync('KANTE_BOARD.recent() cache, expiry, departures-top-up & cancelled departures', async () => {
  const st = { name: 'Here', edges: [{ key: 'A', ll: [7.44, 46.95] as LngLat }, { key: 'B', ll: [7.4404, 46.95] as LngLat }] };
  const now = Math.floor(Date.now() / 1000);
  const dep = (quayId: string, seq: number, inMin: number) => ({
    quayId,
    tripId: 't' + seq,
    serviceDate: '20261209',
    seq,
    dep: now + inMin * 60,
    cancelled: false,
    live: false,
    headsign: 'There',
    number: '',
    line: { mode: Mode.BUS, category: 'B', name: String(seq), operator: '' },
  });
  const quays = [
    { id: 'qA', label: 'A', precision: QuayPrecision.EDGE, pos: coord(st.edges[0].ll) },
    { id: 'qB', label: 'B', precision: QuayPrecision.EDGE, pos: coord(st.edges[1].ll) },
  ];
  let asked = 0;
  let quaysAsked = 0;
  let cancelled = false;
  depHandler = async (req) => {
    asked++;
    if (req.at.case === 'quay') {
      quaysAsked++;
      return { departures: req.at.value === 'qA' ? [dep('qA', 3, 30)] : [], quays };
    }
    const topUps = req.topUp
      ? [{ quayId: 'qA', departures: [dep('qA', 3, 30)] }, { quayId: 'qB', departures: [] }]
      : [];
    const more = cancelled ? [{ ...dep('qB', 4, 9), cancelled: true, plannedLabel: 'A' }] : [];
    return { departures: [dep('qA', 1, 5), dep('qB', 2, 7), ...more], quays, topUps };
  };
  const titles = (b: { tripId: string }[] | null) => (b ? b.map((d) => d.tripId).join(' ') : null);

  eq(KANTE_BOARD.recent(8500001, st, 0), null);
  eq(titles(await KANTE_BOARD.load(8500001, st, 0)), 't1 t2 t3');
  asked = 0;
  eq(titles(KANTE_BOARD.recent(8500001, st, 0)), 't1 t2 t3');
  eq(titles(KANTE_BOARD.recent(8500001, st, 1)), 't1 t2');
  eq(titles(KANTE_BOARD.recent(8500001, st, null)), 't1 t2');
  deepEq(KANTE_BOARD.recent(8500001, st, 1)!.map((d: { edges: number[] }) => d.edges), [[0], [1]]);
  assert(KANTE_BOARD.recent(8500002, st, 0) === null && asked === 0, 'recent cache');

  const realNow = Date.now;
  Date.now = () => realNow() + 61000;
  try {
    assert(KANTE_BOARD.recent(8500001, st, 0) === null && KANTE_BOARD.recent(8500001, st, 1) === null, 'expired');
  } finally {
    Date.now = realNow;
  }

  engineFeatures = new Set(['departures-top-up']);
  asked = 0;
  quaysAsked = 0;
  eq(titles(await KANTE_BOARD.load(8500001, st, 0)), 't1 t2 t3');
  deepEq([asked, quaysAsked], [1, 0]);
  eq(titles(await KANTE_BOARD.load(8500001, st, null)), 't1 t2');

  cancelled = true;
  const c = await KANTE_BOARD.load(8500003, st, null);
  eq(titles(c), 't1 t2 t4');
  deepEq(c.map((d: { cancelled: boolean }) => d.cancelled), [false, false, true]);
  deepEq(c.map((d: { label: string }) => d.label), ['A', 'B', 'B']);
  deepEq(c.map((d: { plannedLabel?: string }) => d.plannedLabel), [undefined, undefined, 'A']);
});

finish('engine_journeys');
