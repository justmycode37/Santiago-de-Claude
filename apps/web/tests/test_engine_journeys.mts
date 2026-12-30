// Engine journey & departure board tests: journey-notes, cancelled journeys, onboard replanning, the engine's choice, paging & KANTE_BOARD cache.
import { resolveSettings } from '../src/settings-store.ts';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  AlertKind,
  AlertSeverity,
  LiveState,
  Mode,
  QuayAccess,
  QuayNoun,
  QuayPrecision,
  WalkKind,
  coord,
  lls,
  pathOf,
  type Journey,
  type Leg,
  type Line,
  type PlanRequest,
  type PlanResponse,
  type RideLeg,
  type StopCall,
  type Walk,
} from '../src/kante-api.ts';
import { fromSwiss } from '../src/swiss-time.ts';
import { trainSplit } from '../src/train-split.ts';
import * as PB from '../src/gen/kante/v1/engine_pb.js';
import {
  SRC_URL,
  assert,
  chosen,
  deepEq,
  eq,
  fakeModule,
  finish,
  group,
  loadMod,
  test,
  testAsync,
  sayer,
  withRules,
} from './test-util.mts';

let prefs: Record<string, unknown> = {
  walkKmh: 4.7,
  maxWalkMin: 15,
  extraChangeMin: 0,
  stepFree: false,
  modes: [],
  lessOutside: false,
};
let planHandler: (req: PlanRequest) => Promise<PlanResponse | null> = async () => null;
const publicPlans: boolean[] = [];
let depHandler: (req: { at: { case: string; value: string }; topUp?: number }) => Promise<unknown> = async () => ({
  departures: [],
  quays: [],
});
let nearbyHandler: typeof depHandler = async () => null;
let tripHandler: () => Promise<unknown> = async () => null;
let refreshHandler: (held: unknown[]) => Promise<unknown> = async () => null;
let walkHandler: () => Promise<Walk> = async () => {
  throw Object.assign(new Error('no way'), { reason: 'refused' });
};
fakeModule(
  'engine.ts',
  {
    KANTE: {
      available: () => true,
      ok: () => true,
      stationIdOf: (uic: string | number) => `st:${uic}`,
      failure: (e: { reason?: string } | null) => e?.reason ?? null,
      trip: () => tripHandler(),
      refresh: (held: unknown[]) => refreshHandler(held),
      walk: () => walkHandler(),
      plan: async (req: PlanRequest, publicTrip = false) => {
        publicPlans.push(publicTrip);
        return chosen(await planHandler(req), req);
      },
      departures: (req: { at: { case: string; value: string }; topUp?: number }) => depHandler(req),
      cached: { departures: (req: Parameters<typeof depHandler>[0]) => nearbyHandler(req) },
    },
  },
  SRC_URL,
);
fakeModule('settings.ts', { SETTINGS: { prefs: () => prefs, routing: () => resolveSettings(prefs).options } }, SRC_URL);

const [N, { KanteJourney }, { KANTE_BOARD }, { eveningOf, lastConnection }] = await Promise.all([
  loadMod('journey-notes.ts'),
  loadMod('engine-journey.ts', SRC_URL),
  loadMod('engine-departures.ts', SRC_URL),
  loadMod('last-connection.ts', SRC_URL),
]);
const call = (
  name: string,
  k: number,
  arr?: number,
  dep?: number,
  pos: LngLat = [7.5, 46.8 + k * 0.01],
  extra: { onRequest?: boolean } = {},
): StopCall =>
  create(PB.StopCallSchema, {
    seq: k,
    arr,
    dep,
    ...extra,
    quay: create(PB.QuaySchema, {
      id: `q${k}`,
      stationId: `st${k}`,
      stationName: name,
      label: '',
      pos: coord(pos),
      precision: QuayPrecision.EDGE,
      noun: QuayNoun.STOP,
    }),
  });
const line = (name: string, category: string, mode: Mode = Mode.RAIL): Line =>
  create(PB.LineSchema, { name, category, mode, operator: 'X' });
const ride = (ln: Line, headsign: string, from: StopCall, to: StopCall, extra: Record<string, unknown> = {}): Leg =>
  create(PB.LegSchema, {
    kind: {
      case: 'ride',
      value: create(PB.RideLegSchema, {
        line: ln,
        headsign,
        tripId: `${ln.name}-${from.seq}`,
        serviceDate: '2026-11-30',
        from,
        to,
        live: LiveState.TIMETABLE,
        ...extra,
      }),
    },
  });
const walk = (kind: WalkKind, dep: number, durationS: number, extra: Record<string, unknown> = {}): Leg =>
  create(PB.LegSchema, {
    kind: {
      case: 'walk',
      value: create(PB.WalkSchema, {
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
        geometry: pathOf([
          [7.5, 46.8],
          [7.5, 46.81],
        ]),
        levels: [{ level: 0 }, { level: 0 }],
        ...extra,
      }),
    },
  });
type AlertInit = MessageInitShape<typeof PB.JourneyAlertSchema>;
const journey = (legs: Leg[], alerts: AlertInit[] = [], id = 'j', extra: Record<string, unknown> = {}): Journey => {
  const f = legs[0].kind,
    l = legs.at(-1)!.kind;
  const dep = f.case === 'ride' ? f.value.from!.dep! : (f.value as Walk).dep,
    arr = l.case === 'ride' ? l.value.to!.arr! : (l.value as Walk).arr;
  return create(PB.JourneySchema, {
    id,
    dep,
    arr,
    durationS: arr - dep,
    transfers: legs.filter((x) => x.kind.case === 'ride').length - 1,
    walkS: 0,
    walkM: 0,
    legs,
    alerts,
    ...extra,
  });
};
const rv = (l: Leg) => l.kind.value as RideLeg,
  wv = (l: Leg) => l.kind.value as Walk;

withRules();
await (await loadMod('rules.ts', SRC_URL)).loadRules();

group('Journey notes & list filtering');
await testAsync('rowNotes, cancelled/missed lists, alerts, walk features, rides & transferMarginS', async () => {
  const T = 1796025600,
    { WARNING, SEVERE, INFO } = AlertSeverity;
  const al = (severity: AlertSeverity, kind: AlertKind, text: string, leg?: number): AlertInit => ({
    severity,
    kind,
    text,
    ...(leg != null ? { leg } : {}),
  });
  const s44 = ride(
    line('S44', 'S'),
    'Thun',
    call('Bern', 1, undefined, T + 600),
    call('Thurnen, Bahnhof', 2, T + 1500),
  );
  const bus = ride(
    line('323', 'B', Mode.BUS),
    'Schwarzenburg',
    call('Thurnen, Bahnhof', 3, undefined, T + 1620),
    call('Riggisberg', 4, T + 2400),
  );
  const change = walk(WalkKind.TRANSFER, T + 1500, 34, { officialMinS: 120, slackS: 86 });
  const planOpts = (journeys: Journey[], listed = journeys, best = listed[0]) => {
    const choice = { offers: listed.map(({ id, dep }) => ({ id, dep })), best: best.id };
    planHandler = async () => create(PB.PlanResponseSchema, { journeys, choice, tookMs: 1, realtime: true });
    return KanteJourney.plans([7.44, 46.95], { lngLat: [7.5, 46.84] });
  };
  const j = (await planOpts([
    journey(
      [walk(WalkKind.ACCESS, T, 570), s44, change, bus],
      [al(WARNING, AlertKind.TIGHT_CHANGE, 'Tight change', 2)],
    ),
  ]))!.best;
  const say = await sayer();
  const spares = (...levels: string[]) => levels.map((level) => ({ level, short: false }));
  assert(
    !N.rowNotes(j).alert &&
      N.rowNotes(j).flag === null &&
      N.rowNotes(j, spares('ok')).flag === null &&
      N.rowNotes(j, [{ level: 'ok', short: true }]).flag === 'tight' &&
      N.rowNotes(j, spares('tight', 'ok')).flag === 'tight' &&
      N.rowNotes(j, spares('tight', 'missed')).flag === 'missed',
    'tight/missed & spares',
  );
  const rn = (ls: Leg[], als: AlertInit[] = []) => N.rowNotes({ ...journey(ls, als), parts: [] }).alert;
  eq(
    [
      rn(
        [s44, change, bus],
        [
          al(INFO, AlertKind.DELAY, 'delay', 0),
          al(WARNING, AlertKind.PLATFORM_CHANGE, 'Bay B', 2),
          al(SEVERE, AlertKind.CANCELLED, 'cancelled', 2),
        ],
      )?.kind,
      rn([s44, change, bus], [al(WARNING, AlertKind.PLATFORM_CHANGE, 'pl 7', 0)]),
      rn([s44]),
      rn([s44, walk(WalkKind.EGRESS, T + 1500, 240)], [al(WARNING, AlertKind.OTHER, 'door', 1)]),
      rn([s44, change, bus], [al(WARNING, AlertKind.OTHER, 'change', 1)])?.leg,
    ],
    [AlertKind.PLATFORM_CHANGE, null, null, null, 1],
  );

  const mkIc = (id: string, dep: number, arr: number, cancelled = false, alerts: AlertInit[] = []) =>
    journey(
      [
        ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + dep), call('Zürich HB', 9, T + arr), {
          cancelled,
        }),
      ],
      alerts,
      id,
    );
  const cancelled = mkIc('c', 360, 3900, true, [al(SEVERE, AlertKind.CANCELLED, 'cancelled', 0)]);
  const sound = journey(
    [ride(line('IR', 'IR'), 'Zürich HB', call('Bern', 1, undefined, T + 420), call('Zürich HB', 9, T + 4200))],
    [],
    's',
  );
  const later = mkIc('l', 2160, 5700),
    missed = journey([s44, change, bus], [al(SEVERE, AlertKind.MISSED_CONNECTION, 'missed', 1)], 'm');
  const o = (await planOpts([cancelled, sound, later, missed], [cancelled, sound, later], sound))!;
  say(o.list[0], {}, [{ cancelled: true }]);
  assert(
    o.list.map((x: { id: string }) => x.id).join() === 'c,s,l' &&
      o.best.id === 's' &&
      N.rowNotes(o.list[0]).cancelled &&
      !N.rowNotes(o.list[1]).cancelled &&
      N.rowNotes(o.list[0]).alert === null,
  );
  say(o.list[0]);
  assert(!N.rowNotes(o.list[0]).cancelled, 'a newer answer says that it runs');

  const unsure = al(WARNING, AlertKind.OTHER, 'No step-free way', 0),
    legs: Leg[] = [walk(WalkKind.ACCESS, T, 570), s44, change, bus];
  const jSh = journey(legs, [
    al(SEVERE, AlertKind.CANCELLED, 'c', 3),
    al(INFO, AlertKind.TIGHT_CHANGE, 'min', 2),
    al(WARNING, AlertKind.TIGHT_CHANGE, 'tight', 2),
    al(INFO, AlertKind.LONG_WALK, 'long', 0),
    unsure,
    al(WARNING, AlertKind.OTHER, 'Whole journey'),
  ]);
  const wFacts = (k: WalkKind, d: number, ex?: Record<string, unknown>) => N.factsOf(wv(walk(k, T, d, ex)));
  const stairsFacts = wFacts(WalkKind.TRANSFER, 122, { stairsUp: 30, stairsDown: 42, stepFree: false }),
    fl = wFacts(WalkKind.ACCESS, 300);
  const lf = N.walkFeatures([{ facts: wFacts(WalkKind.TRANSFER, 437, { lifts: 1, escalators: 2 }) }], false);
  const funi = rv(
    ride(
      line('', 'FUN', Mode.FUNICULAR),
      'Gurten Kulm',
      call('Wabern', 1, undefined, T),
      call('Gurten Kulm', 2, T + 300),
      { headwayS: 900 },
    ),
  );
  const re1 = rv(ride(line('RE1', 'RE'), 'Bern', call('Frutigen', 1, undefined, T), call('Spiez', 2, T + 900)));
  const mkCont = (ln: string) =>
    rv(
      ride(line(ln, 'RE'), 'Bern', call('Spiez', 2, T + 900, T + 960), call('Bern', 3, T + 2700), {
        stayOnBoard: true,
      }),
    );
  const sameR = mkCont('RE1'),
    othR = mkCont('RE2'),
    lineName = (l: RideLeg) => l.line?.name || '';
  const coupled = { ...re1, headsign: 'Domodossola (I) | Zweisimmen' };
  const branch = { ...sameR, headsign: 'Domodossola (I)' },
    other = { ...othR, headsign: 'Zweisimmen' };
  deepEq(trainSplit([coupled, branch]), { next: branch, at: 'Spiez', destination: branch.headsign });
  eq(trainSplit([coupled, other])?.destination, 'Zweisimmen');
  for (const legs of [
    [coupled],
    [re1, sameR],
    [coupled, sameR],
    [coupled, { ...branch, stayOnBoard: false }],
    [coupled, { ...branch, from: call('Thun', 4) }],
    [{ ...coupled, line: line('B', 'B', Mode.BUS) }, branch],
    [{ ...coupled, headsign: 'Domodossola | Domodossola (I)' }, branch],
  ])
    eq(trainSplit(legs), null);
  assert(
    N.topAlerts(jSh)
      .map((a: { text: string }) => a.text)
      .join(' | ') === 'Whole journey' &&
      N.walkAlerts(jSh, [wv(legs[0])])[0]?.text === unsure.text &&
      !N.walkAlerts(jSh, [wv(legs[2])]).length &&
      !N.topAlerts(journey([s44])).length &&
      lf.text.join(', ') === '2 escalators, lift' &&
      lf.stepFree &&
      !N.walkFeatures([{ facts: fl }], false).stepFree &&
      N.walkFeatures([{ facts: fl }], true).stepFree &&
      !N.walkFeatures([{ facts: fl }, {}], true).stepFree &&
      !N.walkFeatures([{ facts: wFacts(WalkKind.ACCESS, 300, { approximate: true }) }], true).stepFree &&
      !N.walkFeatures([{ approxTo: 3, facts: fl }], true).stepFree &&
      KanteJourney.routed(wv(walk(WalkKind.TRANSFER, T, 122, { stairsUp: 30 })))!.facts!.stairsUp === 30 &&
      KanteJourney.routed(wv(walk(WalkKind.ACCESS, T, 300, { approximate: true })))!.facts!.approximate &&
      /^Step-free access not checked/.test(
        N.stairsUnknown([{ approxTo: 3 }], { stepFree: true, fewerStairs: true })!,
      ) &&
      N.stairsUnknown([{ approx: true }], { stepFree: true }) &&
      /^Stairs not checked/.test(N.stairsUnknown([{ approx: true }], { fewerStairs: true })!) &&
      !N.stairsUnknown([{ approxTo: 3 }], {}) &&
      !N.stairsUnknown([{}], { stepFree: true, fewerStairs: true }) &&
      !N.continuesAs({ legs: [re1, sameR] }, lineName).length &&
      N.continuesAs({ legs: [re1, othR] }, lineName)[0] === othR &&
      N.ACCESS[QuayAccess.AUTONOMOUS]!.text === 'Step-free boarding' &&
      N.ACCESS[QuayAccess.AUTONOMOUS]!.ok &&
      !N.ACCESS[QuayAccess.ASSISTED_ON_NOTICE]!.ok,
  );
  const reqJ = await planOpts([
    journey([
      ride(line('B', 'B', Mode.BUS), 'X', call('A', 1, undefined, T), call('C', 3, T + 600), {
        intermediate: [call('B', 2, T + 300, T + 300, undefined, { onRequest: true })],
      }),
    ]),
  ]);
  eq(
    [
      N.walkFeatures([{ facts: stairsFacts }], false).text.join(', '),
      N.officialShort(300, 420),
      N.officialShort(420, 420),
      N.officialShort(300, undefined),
      N.earlyText(T * 1000, (T + 200) * 1000),
      N.earlyText(T * 1000, (T + 30) * 1000),
      N.headwayText({ legs: [funi] }),
      N.headwayText({ legs: [rv(s44)] }),
      reqJ!.best.parts[0].stops[1].onRequest,
    ],
    [
      '30 steps up, 42 steps down',
      'Shorter than the official 7 min change time here',
      '',
      '',
      'to be there 3 min early',
      '',
      'Runs about every 15 min; times are approximate',
      '',
      true,
    ],
  );
  for (const [p, want] of [
    [{}, 0],
    [{ walkKmh: 3 }, 60],
    [{ walkKmh: 4 }, 60],
    [{ stepFree: true }, 60],
    [{ wheelchair: true }, 60],
    [{ walkKmh: 3, extraChangeMin: 3 }, 180],
  ] as [Record<string, unknown>, number][]) {
    const w = prefs;
    prefs = { ...prefs, ...p };
    try {
      eq(KanteJourney.options().transferMarginS, want);
    } finally {
      prefs = w;
    }
  }
});

group('Onboard planning, paging & board cache');
await testAsync('KanteJourney.onboard(): the ride on from here, and its via', async () => {
  const now = Math.floor(Date.now() / 1000),
    t0 = now - 300,
    llK = (k: number): LngLat => [7.4 + k * 0.0066, 46.95],
    busLn = line('10', 'B', Mode.BUS);
  const callK = (k: number) =>
    call(`Stop ${k}`, k, k ? t0 + k * 120 - 20 : undefined, k < 5 ? t0 + k * 120 : undefined, llK(k));
  const path = Array.from({ length: 51 }, (_, k): LngLat => [7.4 + k * 0.00066, 46.95 + (k % 10 === 5 ? 0.0002 : 0)]);
  const trip = create(PB.TripSchema, {
    tripId: 'bus10',
    serviceDate: '2026-11-27',
    line: busLn,
    headsign: 'East',
    calls: [0, 1, 2, 3, 4, 5].map(callK),
    path: pathOf(path),
    pathAt: [0, 10, 20, 30, 40, 50],
    straightHops: [1, 4],
    live: LiveState.OBSERVED,
    liveInfo: { state: LiveState.OBSERVED },
  });
  const rLeg = (from: number, to: number, extra: Record<string, unknown> = {}) =>
    ride(busLn, 'East', callK(from), callK(to), {
      tripId: 'bus10',
      serviceDate: '2026-11-27',
      intermediate: Array.from({ length: Math.max(0, to - from - 1) }, (_, i) => callK(from + 1 + i)),
      path: pathOf(path.slice(from * 10, to * 10 + 1)),
      pathAt: Array.from({ length: to - from + 1 }, (_, i) => i * 10),
      onboard: true,
      live: LiveState.OBSERVED,
      ...extra,
    });
  const eg = (dep: number) =>
    walk(WalkKind.EGRESS, dep, 120, {
      distanceM: 150,
      from: { pos: coord([7.433, 46.95]) },
      to: { pos: coord([7.434, 46.951]) },
      geometry: pathOf([llK(5), [7.434, 46.951]]),
    });
  const jOf = (id: string, legs: Leg[], arr: number, alerts: AlertInit[] = []) =>
    journey(legs, alerts, id, { dep: now, arr, durationS: arr - now, transfers: 0, walkS: 120, walkM: 150 });
  const dest = { lngLat: [7.434, 46.951] as LngLat };
  let sent: PlanRequest | null = null,
    ans: PlanResponse | null = null;
  planHandler = async (b) => ((sent = b), ans);
  const respond = (js: Journey[]) => {
    ans = create(PB.PlanResponseSchema, { journeys: js, tookMs: 1, realtime: true });
  };
  const askedOb = () => (sent!.start.case === 'onboard' ? sent!.start.value : null)!;
  const runOb = (next: number | null = 3, via?: unknown, t = Date.now()) =>
    KanteJourney.onboard(trip, t, 2, next, dest, undefined, via);

  respond([jOf('a', [rLeg(3, 5), eg(t0 + 580)], t0 + 700)]);
  await runOb(3);
  const obNext = askedOb().tripId === 'bus10' && askedOb().nextSeq === 3 && !sent!.via?.length;
  for (const next of [1, null]) {
    await runOb(next);
    eq(askedOb().nextSeq, undefined);
  }
  await runOb(3, { lngLat: [7.56, 46.48], stayS: 1800 });
  const obViaPl =
    sent!.via.length === 1 &&
    sent!.via[0].place?.pos?.lonE7 === 75600000 &&
    sent!.via[0].place.id === undefined &&
    sent!.via[0].stayS === 1800;
  await runOb(3, { kanteId: 'st:v', lngLat: [7.56, 46.48], stayS: 0 });
  const obViaBoth = sent!.via[0].place?.id === 'st:v';
  const ob = (await runOb(3, undefined, 1234))!,
    r = ob.best.parts[0];
  assert(
    obNext &&
      obViaPl &&
      obViaBoth &&
      r.type === 'ride' &&
      r.from.seq === 2 &&
      r.to.seq === 5 &&
      r.stops.length === 4 &&
      lls(r.legs[0].path).length === 31 &&
      r.legs[0].pathAt.join() === '0,10,20,30' &&
      r.legs[0].straightHops.join() === '2' &&
      !!KanteJourney.ridePath(r) &&
      ob.best.dep === t0 + 240 &&
      ob.best.t0 === (t0 + 240) * 1000 &&
      r.live[0].trip === trip &&
      r.live[0].at === 1234 &&
      ob.list.length === 1 &&
      !ob.earlier &&
      !ob.later &&
      !ob.walk,
    'onboard & via',
  );
  respond([jOf('b', [rLeg(3, 3, { intermediate: [], path: '', pathAt: [] }), eg(t0 + 340)], t0 + 460)]);
  const ob2 = (await runOb(3, undefined, 1))!.best.parts[0];
  eq([ob2.from.seq, ob2.to.seq, ob2.stops.length], [2, 3, 2]);
  for (const none of [create(PB.PlanResponseSchema, { choice: {} }), null]) {
    ans = none;
    eq(await runOb(3, undefined, 1), null);
  }
});

const idsOf = (js: { id: string }[]) => js.map((j) => j.id);
await testAsync(
  "the engine's own choice: its list, best and wanted journey as they come, one request, and the choice sent back for the next page",
  async () => {
    const T = 1796025600,
      j = (id: string, dep: number) =>
        journey([ride(line('IC1', 'IC'), 'X', call('A', 1, undefined, T + dep), call('B', 2, T + dep + 600))], [], id);
    const offer = (id: string, dep: number) => ({ id, rides: id, dep: T + dep, arr: T + dep + 600, outsideMs: 5 });
    const asks: PlanRequest[] = [],
      W = journey([walk(WalkKind.DIRECT, T, 900)], [], 'walk-1');
    const pages: Record<string, MessageInitShape<typeof PB.PlanResponseSchema>> = {
      // (neither by departure nor with the first one there as the best: as the engine says)
      '': {
        journeys: [j('c', 300), j('a', 100)],
        walkOnly: W,
        later: 'l:1',
        choice: { offers: [offer('c', 300), offer('a', 100)], best: 'c' },
      },
      'l:1': { journeys: [j('d', 50)], choice: { offers: [offer('d', 50), offer('c', 300)], best: 'd', wanted: 'd' } },
    };
    planHandler = async (req) => (asks.push(req), create(PB.PlanResponseSchema, pages[req.page || '']));
    const was = prefs,
      plan = (want?: unknown) => KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null, want);
    prefs = { ...prefs, lessOutside: true };
    try {
      {
        const o = (await plan({ rides: 'st:x|1|st:y|1' }))!,
          first = [idsOf(o.list), o.best.id, o.shared, o.walk?.id, o.later];
        deepEq([asks.length, first], [1, [['c', 'a'], 'c', null, 'walk-1', true]]);
        const c = o.list[0];
        await KanteJourney.more(o, 'later');
        const sent = asks.at(-1)!.choose!;
        deepEq([idsOf(o.list), o.best.id, o.shared?.id, o.later, o.list[1] === c], [['d', 'c'], 'd', 'd', false, true]);
        deepEq(
          [sent.lessOutside, sent.wanted?.rides, sent.shown?.offers.map((x) => x.id), sent.shown?.best],
          [true, 'st:x|1|st:y|1', ['c', 'a'], 'c'],
        );
      }
      deepEq(publicPlans.slice(-2), [false, false]);
      const open = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null, undefined, undefined, true);
      await KanteJourney.more(open, 'later');
      deepEq(publicPlans.slice(-2), [true, true]);
      pages[''] = { journeys: [], choice: { offers: [] } };
      eq(await plan(), null);
      pages[''] = { journeys: [], walkOnly: W, choice: { offers: [], best: 'walk-1' } };
      const o = (await plan())!;
      deepEq([o.list.length, o.best === o.walk, o.shared], [0, true, undefined]);
    } finally {
      prefs = was;
    }
  },
);

await testAsync('the next page: late trains take the place of what they were', async () => {
  const T = 1796025600,
    was = prefs;
  const j = (trip: string, dep: number, late = 0) =>
    journey(
      [
        ride(
          line('IC1', 'IC'),
          'X',
          { ...call('A', 1, undefined, T + dep), aimedDep: T + dep },
          call('B', 2, T + dep + 600 + late),
          { tripId: trip, serviceDate: '2026-11-30' },
        ),
      ],
      [],
      `${trip}-${late}`,
    );
  const offer = (trip: string, dep: number, late = 0) => ({
    id: `${trip}-${late}`,
    rides: trip,
    dep: T + dep,
    arr: T + dep + 600 + late,
  });
  const pages: Record<string, MessageInitShape<typeof PB.PlanResponseSchema>> = {};
  planHandler = async (req) => create(PB.PlanResponseSchema, pages[req.page || '']);
  const plan = () => KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] });
  try {
    prefs = { ...prefs, lessOutside: false };
    pages[''] = { journeys: [j('a', 100)], later: 'l:1', choice: { offers: [offer('a', 100)], best: 'a-0' } };
    pages['l:1'] = {
      journeys: [j('a', 100, 300), j('b', 900)],
      choice: { offers: [offer('a', 100, 300), offer('b', 900)], best: 'a-300' },
    };
    const o = (await plan())!;
    const first = await KanteJourney.more(o, 'later', () => o.list[0]);
    deepEq([idsOf(o.list), o.best.id, first.selected?.id], [['a-300', 'b-0'], 'a-300', 'a-300']);

    pages[''] = {
      journeys: [j('a', 100), j('x', 500)],
      earlier: 'e:1',
      later: 'l:1',
      choice: { offers: [offer('a', 100), offer('x', 500)], best: 'a-0' },
    };
    const shown = (await plan())!;
    let selected = shown.list[0];
    const pending = KanteJourney.more(shown, 'later', () => selected);
    selected = shown.list[1];
    const added = await pending;
    deepEq(idsOf(shown.list), ['a-300', 'x-0', 'b-0']);
    assert(added.selected === selected && shown.earlier && !shown.later);
  } finally {
    prefs = was;
  }
});

await testAsync('Flexible arrivals send a bounded query, preserving defaults and rejecting old answers', async () => {
  const before = prefs,
    requests: PlanRequest[] = [];
  const query = {
    mode: 'arr' as const,
    date: '2027-01-06',
    time: '00:25',
    windowS: 2700,
    preferences: { lessWalking: true, flatter: true, fewerChanges: false, lessOutside: false },
  };
  const search = () => KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, query);
  try {
    prefs = { ...prefs, lessOutside: true };
    planHandler = async (req) => {
      requests.push(req);
      return create(PB.PlanResponseSchema, { choice: { ranked: true } });
    };
    eq(await search(), null);
    const req = requests[0];
    deepEq(
      [
        req.arriveBy,
        req.time,
        req.choose?.windowS,
        req.choose?.lessWalking,
        req.choose?.flatter,
        req.choose?.lessOutside,
        req.choose?.strictWalk,
        req.options?.hills,
      ],
      [true, fromSwiss(query.date, query.time) / 1000, 2700, true, true, false, true, PB.Hills.AVOID],
    );
    eq(prefs.lessOutside, true);
    planHandler = async () => create(PB.PlanResponseSchema, { choice: {} });
    const error = await search().then(
      () => '',
      (e: Error) => e.message,
    );
    assert(error.includes('does not support flexible journeys'));
  } finally {
    prefs = before;
  }
});

await testAsync('A map refresh keeps the shared trip’s window and preferences without paging', async () => {
  const requests: PlanRequest[] = [];
  const T = fromSwiss('2027-01-06', '10:15') / 1000;
  const trip = journey([
    walk(WalkKind.ACCESS, T, 60, { approximate: true }),
    ride(line('IC1', 'IC'), 'B', { ...call('A', 1, undefined, T + 60), aimedDep: T + 60 }, call('B', 2, T + 600)),
  ]);
  planHandler = async (req) => {
    requests.push(req);
    return create(PB.PlanResponseSchema, {
      journeys: [trip],
      later: requests.length === 1 ? 'later' : undefined,
      choice: { ranked: true, best: trip.id, wanted: trip.id, offers: [{ id: trip.id }] },
    });
  };
  const options = await KanteJourney.plans(
    [7.44, 46.95],
    { lngLat: [7.45, 46.96] },
    {
      mode: 'dep',
      date: '2027-01-06',
      time: '10:15',
      windowS: 1800,
      preferences: { lessWalking: true, flatter: false, fewerChanges: true, lessOutside: true },
    },
    { rides: `st1|${T + 120}|st2|IC1` },
  );
  eq(await KanteJourney.again(options, options.shared), null);
  deepEq(publicPlans.slice(-2), [false, false]);
  deepEq(requests[1], {
    ...requests[0],
    choose: { ...requests[0].choose, wanted: { rides: `st1|${T + 60}|st2|IC1` } },
  });
  assert(options.request.choose.shown);
  assert(await KanteJourney.more(options, 'later'), 'the rejected refresh left the visible list pageable');
});

await testAsync('station board remembers a cancellation through a timetable-only refresh', async () => {
  const st = { name: 'Bern', edges: [] };
  const dep = {
    tripId: 'cancelled-train',
    serviceDate: '20330518',
    seq: 3,
    dep: Math.floor(Date.now() / 1000) + 300,
    quayId: 'b',
    plannedLabel: '7',
  };
  const read = async (realtime: boolean, cancelled: boolean) => {
    depHandler = async () => ({
      departures: [{ ...dep, cancelled }],
      quays: [{ id: 'b', label: '8' }],
      realtime,
    });
    return KANTE_BOARD.load('station-board', st);
  };
  await read(true, true);
  const board = await read(false, false);
  eq(board[0].cancelled, true);
  const page = KANTE_BOARD.page(board, dep.dep * 1000, { key: '7', points: [] }, 1);
  deepEq(page.rows, [{ index: 0, repeat: 0, show: true, changed: true }]);
  eq(page.others, false);
  await read(true, false);
  eq((await read(false, false))[0].cancelled, false);
});
await testAsync(
  'KANTE_BOARD.recent() cache, expiry, the platforms’ own departures in one call & cancelled ones',
  async () => {
    const st = {
      name: 'Here',
      edges: [
        { key: 'A', ll: [7.44, 46.95] as LngLat },
        { key: 'B', ll: [7.4404, 46.95] as LngLat },
      ],
    };
    const now = Math.floor(Date.now() / 1000),
      quays = st.edges.map((e) => ({ id: 'q' + e.key, label: e.key, precision: QuayPrecision.EDGE, pos: coord(e.ll) }));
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
    let asked = 0,
      quaysAsked = 0,
      cancelled = false;
    depHandler = async (req) => {
      asked++;
      if (req.at.case === 'quay')
        return (quaysAsked++, { departures: req.at.value === 'qA' ? [dep('qA', 3, 30)] : [], quays });
      const topUps = req.topUp
        ? [
            { quayId: 'qA', departures: [dep('qA', 3, 30)] },
            { quayId: 'qB', departures: [] },
          ]
        : [];
      const more = cancelled ? [{ ...dep('qB', 4, 9), cancelled: true, plannedLabel: 'A' }] : [];
      return { departures: [dep('qA', 1, 5), dep('qB', 2, 7), ...more], quays, topUps };
    };
    const titles = (b: { tripId: string }[] | null) => (b ? b.map((d) => d.tripId).join(' ') : null);
    eq([KANTE_BOARD.recent(8500001, st, 0), titles(await KANTE_BOARD.load(8500001, st, 0))], [null, 't1 t2 t3']);
    asked = 0;
    deepEq(
      [
        [0, 1, null].map((e) => titles(KANTE_BOARD.recent(8500001, st, e))),
        KANTE_BOARD.recent(8500001, st, 1)!.map((d: { edges: number[] }) => d.edges),
        KANTE_BOARD.recent(8500002, st, 0),
        asked,
      ],
      [['t1 t2 t3', 't1 t2', 't1 t2'], [[0], [1]], null, 0],
    );
    const realNow = Date.now;
    Date.now = () => realNow() + 61000;
    try {
      eq([KANTE_BOARD.recent(8500001, st, 0), KANTE_BOARD.recent(8500001, st, 1)], [null, null]);
    } finally {
      Date.now = realNow;
    }
    asked = quaysAsked = 0;
    eq(
      [
        titles(await KANTE_BOARD.load(8500001, st, 0)),
        asked,
        quaysAsked,
        titles(await KANTE_BOARD.load(8500001, st, null)),
      ],
      ['t1 t2 t3', 1, 0, 't1 t2'],
    );
    cancelled = true;
    const c = await KANTE_BOARD.load(8500003, st, null);
    deepEq(
      [
        titles(c),
        c.map((d: { cancelled: boolean }) => d.cancelled),
        c.map((d: { label: string }) => d.label),
        c.map((d: { plannedLabel?: string }) => d.plannedLabel),
      ],
      ['t1 t2 t4', [false, false, true], ['A', 'B', 'B'], [undefined, undefined, 'A']],
    );
  },
);
await testAsync('nearby board retries stay local and a miss leaves public boards available', async () => {
  const st = { name: 'Bern', edges: [] },
    asked: string[] = [];
  nearbyHandler = async ({ at }) => {
    asked.push('local ' + at.value);
    throw Object.assign(new Error('unknown station'), { reason: 'refused', code: 5 });
  };
  depHandler = async ({ at }) => {
    asked.push('public ' + at.value);
    return { departures: [], quays: [] };
  };
  await KANTE_BOARD.nearby('Parentch:1:sloid:7009', st);
  deepEq(asked, ['local st:Parentch:1:sloid:7009', 'local st:ch:1:sloid:7009']);
  await KANTE_BOARD.load('Parentch:1:sloid:7009', st);
  eq(asked.at(-1), 'public st:Parentch:1:sloid:7009');
});
await testAsync('a nearby board without live data is shown, and says that it is by the timetable', async () => {
  const st = { name: 'Bern', edges: [] },
    dep = { tripId: 't', dep: 2e9, quayId: 'q', headsign: 'There', line: { mode: Mode.BUS, name: '1' } };
  for (const realtime of [true, false]) {
    nearbyHandler = async () => ({ departures: [dep], quays: [], realtime });
    const board = await KANTE_BOARD.nearby(realtime ? 'a' : 'b', st);
    deepEq(
      board.map((d: { isPlanOnly?: boolean }) => !!d.isPlanOnly),
      [!realtime],
    );
  }
});
await testAsync('a late departure cannot become a cached board after leaving the page', async () => {
  const st = { name: 'Bern', edges: [] },
    controller = new AbortController();
  depHandler = async () => {
    controller.abort();
    return {
      departures: [{ tripId: 'old', dep: 2e9, quayId: 'q', headsign: 'There', line: { mode: Mode.BUS, name: '1' } }],
      quays: [],
    };
  };
  eq(
    await KANTE_BOARD.load(8507012, st, null, false, controller.signal).then(
      () => 'answered',
      (e: Error) => e.name,
    ),
    'AbortError',
  );
  eq(KANTE_BOARD.recent(8507012, st), null);
});
await testAsync('KANTE_BOARD.load(): only an unknown station is remembered as one', async () => {
  const st = { name: 'Bern', edges: [] },
    no = (message: string, code: number) => Object.assign(new Error('engine: ' + message), { reason: 'refused', code });
  let error: Error | null = null,
    asked = 0;
  depHandler = async () => {
    asked++;
    if (error) throw error;
    return { departures: [], quays: [] };
  };
  const load = (uic: number) =>
    ((asked = 0),
    KANTE_BOARD.load(uic, st).then(
      () => 'board',
      (e: Error) => e.message,
    )).then((r: string) => [r, asked, KANTE_BOARD.stationId(uic)]);
  error = no('[invalid_argument] time out of range', 3);
  deepEq(
    await load(8507000),
    ['engine: [invalid_argument] time out of range', 1, 'st:8507000'],
    'the time refused: said',
  );
  error = null;
  deepEq(await load(8507000), ['board', 1, 'st:8507000'], 'then asked again');
  for (const [uic, e] of [
    [8507001, no('[invalid_argument] unknown station', 3)],
    [8507002, no('[not_found] no station', 5)],
  ] as const) {
    error = e;
    deepEq(
      [await load(uic), await load(uic)],
      [
        ['board', 1, null],
        ['board', 0, null],
      ],
      e.message,
    );
  }
});
test('the departure delay adds up to the displayed clock minute', () => {
  const [d] = KANTE_BOARD.toBoard(
    { name: 'Bern', edges: [] },
    {
      quays: [],
      departures: [
        { quayId: 'q', dep: 14 * 60 + 10, aimedDep: 12 * 60 + 50, live: true, headsign: 'Thun', number: '' },
      ],
    },
  );
  eq(d.late, 2);
});
await testAsync('one line, one badge: journeys, the departure board and the map', async () => {
  const { KANTE_LIVE } = await loadMod('live.ts', SRC_URL),
    st = { name: 'Vitznau', edges: [] };
  const shown = (mode: Mode, category: string, name: string) => {
    const l = line(name, category, mode),
      of = (x: { category: string; number: string }) => `${x.category} ${x.number}`;
    const [d] = KANTE_BOARD.toBoard(st, {
      quays: [],
      departures: [{ quayId: 'q', dep: 1, headsign: 'Rigi', number: '', line: l }],
    });
    return [KanteJourney.line(l, 'Rigi'), d.shown, KANTE_LIVE.journeyLike(l, 'Rigi')].map(of);
  };
  for (const [mode, category, name, want] of [
    [Mode.RACK, 'CC', 'R88', 'R R88'],
    [Mode.RACK, 'CC', '63', 'R 63'],
    [Mode.RAIL, 'S', 'S5', 'S 5'],
    [Mode.BUS, 'B', '12', 'B 12'],
    [Mode.CABLEWAY, 'PB', 'PB 3', 'PB 3'],
  ] as const)
    deepEq(shown(mode, category, name), [want, want, want], `${category} ${name}`);
  eq(KANTE_LIVE.journeyLike({ category: 'IC', name: 'IC 8' }).category, 'IC', 'no mode given: its own category');
});
group('Step-free boarding');
await testAsync('keep the strongest warning and ignore a stop that the train skips', async () => {
  const { journeyOf } = await loadMod('engine-journey.ts', SRC_URL);
  const first = call('Bern', 1, undefined, 1000),
    next = call('Olten', 1, undefined, 2000);
  next.quay!.access = QuayAccess.NOT_ACCESSIBLE;
  const trip = journeyOf(
    journey([
      ride(line('S1', 'S'), 'Olten', first, call('Olten', 2, 1600)),
      ride(line('S2', 'S'), 'Zürich', next, call('Zürich', 2, 2600)),
    ]),
  );
  const rides = trip.parts.filter((p: { type: string }) => p.type === 'ride');
  deepEq(N.boardingNotice(rides), { unknown: false, severe: true, text: 'Not wheelchair accessible', stop: 'Olten' });
  const say = await sayer();
  say(trip, {}, [{}, { board: { leftOut: true } }]);
  deepEq(N.boardingNotice(rides), {
    unknown: true,
    severe: false,
    text: 'Step-free boarding not confirmed',
    stop: 'Bern',
  });
  rides[0].from.quay.access = QuayAccess.AUTONOMOUS;
  eq(N.boardingNotice(rides), null);
});

group('Joining a friend\u2019s trip');
await testAsync('joinPlans: engine failures, requests at a time, other ways, journeys already gone', async () => {
  const { joinPlans, meetingOf } = await loadMod('join-trip.ts', SRC_URL);
  publicPlans.length = 0;
  const realNow = Date.now,
    oldWalk = walkHandler,
    T = 1796025600,
    HOME: LngLat = [7.0, 46.5],
    N_STOPS = 40,
    ic = line('IC 8', 'IC');
  const calls = Array.from({ length: N_STOPS }, (_, k) => call(`S${k}`, k, T + 3600 + k * 120, T + 3600 + k * 120));
  const own = ride(ic, 'Brig', calls[10], calls[N_STOPS - 1], {
    tripId: 'ic',
    otherWays: [{ walkS: 60, dep: T, arr: T + 60 }],
  });
  const { journeyOf } = await loadMod('engine-journey.ts', SRC_URL),
    friend = journeyOf(journey([own]));
  friend.said = create(PB.JourneySaidSchema, { leave: T, rides: [{}] });
  const dest = { lngLat: [7.5, 47.2] as LngLat };
  const down = () => Object.assign(new Error('engine: no answer'), { reason: 'down' }),
    refused = () => Object.assign(new Error('engine: no'), { reason: 'refused' });
  const res = (...journeys: Journey[]) => create(PB.PlanResponseSchema, { journeys, realtime: true });
  const feeder = (q: StopCall, by: number) =>
    journey([
      ride(
        line('B1', 'B', Mode.BUS),
        'x',
        call('Home', 90, undefined, by - 600),
        { ...q, arr: by, dep: undefined } as StopCall,
        { tripId: 'bus' },
      ),
    ]);
  const alone = (dep: number) =>
    journey(
      [ride(line('R1', 'R'), 'x', call('Home', 90, undefined, dep), call('End', 91, dep + 1800), { tripId: 'r1' })],
      [],
      `solo${dep}`,
    );
  let solo = T + 1800,
    asks: PlanRequest[] = [],
    busy = 0,
    most = 0;
  const slowly = async <T,>(fn: () => T): Promise<T> => {
    most = Math.max(most, ++busy);
    await new Promise((go) => setTimeout(go, 0));
    try {
      return fn();
    } finally {
      busy--;
    }
  };
  const stopOf = (req: PlanRequest) => calls.find((c) => c.quay!.stationId === req.to?.id);
  const answers = (toStop: (c: StopCall, by: number) => PlanResponse) => (req: PlanRequest) =>
    slowly(() => {
      asks.push(req);
      const c = stopOf(req);
      return c ? toStop(c, req.time!) : res(alone(req.arriveBy ? solo : T + 60));
    });
  const run = async () => {
    [asks, busy, most] = [[], 0, 0];
    return joinPlans(HOME, dest, friend);
  };
  const failsAs = async (why: string, msg: string) =>
    eq(
      await run().then(
        () => 'answered',
        (e: { reason?: string }) => e.reason,
      ),
      why,
      msg,
    );
  Date.now = () => T * 1000;
  try {
    tripHandler = () => slowly(() => ({ calls, path: '', pathAt: [], straightHops: [] }));
    planHandler = answers((c, by) => res(feeder(c, by)));
    const o = await run(),
      met = o.list.filter(meetingOf);
    assert(met.length > 0 && asks.length === N_STOPS, `ways found: ${met.length} of ${asks.length}`);
    eq([most, busy], [6, 0], 'six requests at a time');
    for (const j of met) {
      const r = j.legs.map((l: Leg) => rv(l)).find((x: RideLeg) => x.tripId === 'ic');
      eq(r.otherWays, [], 'their other ways start at their stop');
      eq(j.said, undefined, 'nothing was said of the way there: nor of the whole');
      eq(meetingOf(j).checked, false, 'nobody has checked it');
    }
    // The same platform walk either starts the trip or needs an earlier bus to the other platform.
    const allStops = tripHandler,
      by = calls[10].dep! - 60;
    tripHandler = async () => ({ calls: [calls[10], calls.at(-1)] });
    walkHandler = async () => wv(walk(WalkKind.TRANSFER, T, 3600));
    planHandler = answers(() => res());
    const soloOnly = await joinPlans([7.5, 46.9], dest, friend);
    eq(
      soloOnly.list.map((j: Journey) => j.id),
      [`solo${solo}`],
      'no walk within the limit and no feeder',
    );
    eq(meetingOf(soloOnly.best), null);
    walkHandler = async () => wv(walk(WalkKind.TRANSFER, T, 90));
    const near = await joinPlans([7.5, 46.9], dest, friend);
    eq([wv(near.best.legs[0]).kind, near.best.dep], [WalkKind.ACCESS, by - 90]);
    planHandler = answers((_, time) => res(feeder(call('Bus', 91), time)));
    const far = await run();
    eq(
      asks.filter(stopOf).map((q) => q.time),
      [by, by - 90],
    );
    const change = wv(far.best.legs[1]);
    eq([change.kind, change.dep, change.arr], [WalkKind.TRANSFER, by - 90, by]);
    tripHandler = allStops;
    walkHandler = oldWalk;
    planHandler = answers((c, by) => res(feeder(c, by)));
    // The bus is five minutes late by now: they show it, and what the engine says by it.
    const late = Object.assign(call('Home', 90, undefined, T + 300), { live: true });
    refreshHandler = async (held) => ({
      trips: [{ tripId: 'bus', serviceDate: rv(met[0].legs[0]).serviceDate, calls: [late] }],
      said: held.map(() => create(PB.JourneySaidSchema, { leave: T + 300, lateMin: 5, rides: [{}, {}] })),
      realtime: true,
    });
    let most1 = 0;
    const answered = refreshHandler;
    refreshHandler = (held) => {
      most1 = Math.max(
        most1,
        (held as { legs: unknown[] }[]).reduce((n, h) => n + h.legs.length, 0),
      );
      return answered(held);
    };
    for (const j of (await run()).list.filter(meetingOf)) {
      const [bus, train] = j.parts.filter((p: { type: string }) => p.type === 'ride');
      eq([bus.from.dep, bus.live[0].at, train.live[0].at, j.said.lateMin], [T + 300, T * 1000, 0, 5], 'as it runs now');
    }
    // Their train is later by now: so is the meeting. And the latest way does not run any more: the next one takes its place.
    const now = calls.map((c) => ({ ...c, arr: c.arr! + 240, dep: c.dep! + 240, live: true }));
    refreshHandler = async (held) => ({
      trips: [{ tripId: 'ic', serviceDate: rv(own).serviceDate, calls: now }],
      said: held.map((h) => {
        const { dep, toSeq } = (h as { legs: { kind: { value: { dep: number; toSeq: number } } }[] }).legs[0].kind
          .value;
        return create(PB.JourneySaidSchema, { leave: dep - 60, rides: [{ cancelled: off(toSeq) }, {}] });
      }),
      realtime: true,
    });
    let off = (seq: number): boolean => seq === 20;
    // (from the 20th stop on the bus is quicker: a second way, later there but less time together)
    planHandler = answers((c, by) => {
      const j = feeder(c, by);
      if (c.seq >= 20) j.dep = rv(j.legs[0]).from!.dep! += 400;
      return res(j);
    });
    const later = await run(),
      ways = later.list.filter(meetingOf);
    eq(
      ways.map((j: { legs: Leg[] }) => rv(j.legs[0]).to!.seq),
      [21, 10],
      'not the 20th stop: its bus is cancelled',
    );
    eq(later.best, ways[0]);
    for (const j of ways) {
      const m = meetingOf(j),
        was = calls.find((c) => c.seq === m.seq)!;
      eq([m.at, m.until], [(was.dep! + 240) * 1000, (calls.at(-1)!.arr! + 240) * 1000], 'as their train runs now');
      eq([m.togetherS, m.extraS], [(m.until - m.at) / 1000, Math.max(0, solo - (j.said.leave as number))]);
    }
    off = () => true;
    const none = await run();
    eq([none.list.filter(meetingOf).length, none.list.length > 0], [0, true], 'none of them runs: the way alone');
    planHandler = answers((c, by) => res(feeder(c, by)));
    assert(most1 > 0 && most1 <= 100, `no more legs than one question may have: ${most1}`);
    refreshHandler = async () => null;

    // Nobody says how they run now: what was said of the friend's trip counts still, and what is known to run comes first.
    const said = (j: Journey, init: MessageInitShape<typeof PB.JourneySaidSchema> = {}) =>
      Object.assign(j, {
        said: create(PB.JourneySaidSchema, { leave: j.dep, rides: [{ firstLeg: 0, lastLeg: 0 }], ...init }),
      });
    const end = calls.at(-1)!.arr!,
      next = ride(line('S3', 'S'), 'x', call('S39', 1, undefined, end + 1800), call('End', 2, end + 3600), {
        tripId: 's3',
      });
    const theirs = (cancelled: boolean) =>
      journeyOf(
        said(journey([own, next]), {
          rides: [
            { firstLeg: 0, lastLeg: 0 },
            { firstLeg: 1, lastLeg: 1, cancelled },
          ],
          changes: [{ level: PB.ChangeLevel.OK, stayS: 600 }],
        }),
      );
    const sets = (f: unknown) => joinPlans(HOME, dest, f);
    planHandler = (req) =>
      slowly(() => {
        const c = stopOf(req);
        return res(said(c ? feeder(c, req.time!) : alone(solo)));
      });
    const open = await sets(theirs(false)),
      kept = open.list.filter(meetingOf);
    eq(open.list[0].id, `solo${solo}`, 'the way alone is known to run: it comes first');
    assert(kept.length > 0 && kept.every((j: Journey) => !meetingOf(j).checked));
    const whole = kept.find((j: Journey) => j.id.startsWith('join:ic:')).said;
    eq(
      whole.rides.map((r: { firstLeg: number; lastLeg: number }) => [r.firstLeg, r.lastLeg]),
      [
        [0, 0],
        [1, 1],
        [2, 2],
      ],
      'each with its own ride',
    );
    eq(
      whole.changes.map((c: { level: number; stayS: number }) => [c.level, c.stayS]),
      [
        [0, 0],
        [PB.ChangeLevel.OK, 600],
      ],
    );
    eq(
      (await sets(theirs(true))).list.map((j: Journey) => j.id),
      [`solo${solo}`],
      'their second train is cancelled: no way with it',
    );
    refreshHandler = async (held) => ({
      trips: [],
      said: held.map((h, i) => (i % 2 ? (h as { said: object }).said : create(PB.JourneySaidSchema))),
      realtime: true,
    });
    const sure = (await sets(theirs(false))).list.flatMap((j: Journey) => meetingOf(j)?.checked ?? []);
    eq(new Set(sure).size, 2);
    eq(sure.indexOf(false), sure.lastIndexOf(true) + 1, 'the checked ones first');
    refreshHandler = async () => null;

    tripHandler = planHandler = () =>
      slowly(() => {
        throw down();
      });
    await failsAs('down', 'engine down: an error, not "no connection"');
    tripHandler = () => slowly(() => ({ calls, path: '', pathAt: [], straightHops: [] }));
    let sent = 0;
    planHandler = () => (
      sent++,
      slowly(() => {
        throw down();
      })
    );
    await failsAs('down', 'lost after the trip came');
    assert(sent <= 12, `stops asking an engine that is down: ${sent}`);
    planHandler = answers(() => {
      throw down();
    });
    eq(
      (await run()).list.map((j: Journey) => j.id),
      [`solo${solo}`],
      'ways together lost, the way alone answered: shown',
    );
    let n = 0;
    planHandler = answers((c, by) => {
      if (n++ % 4 === 0) throw down();
      return res(feeder(c, by));
    });
    assert((await run()).list.some(meetingOf), 'some lost, some found: shows what was found');

    planHandler = answers(() => {
      throw refused();
    });
    const left = await run();
    eq(
      [left.list.map((j: Journey) => j.id), left.request.body.arriveBy],
      [[`solo${solo}`], true],
      'none caught: the way alone',
    );
    solo = T - 60;
    const gone = await run();
    eq(
      [
        gone.list.map((j: Journey) => j.id),
        gone.list.some(meetingOf),
        !!gone.request.body.arriveBy,
        asks.at(-1)!.time ?? null,
      ],
      [[`solo${T + 60}`], false, false, null],
      'the way alone has left: planned from now',
    );
  } finally {
    walkHandler = oldWalk;
    assert(publicPlans.length > 0 && !publicPlans.includes(true), 'Every join and fallback plan stays local');
    Date.now = realNow;
  }
});
group('The last connection home');
await testAsync(
  'the last sensible one before 04:00: not the first train, a night at a station, a cancelled or a missed one',
  async () => {
    prefs = { ...prefs, lessOutside: false };
    const at = (hm: string, day = '2027-01-16') => fromSwiss(day, hm) / 1000,
      asks: PlanRequest[] = [];
    const go = (id: string, dep: number, min: number, cancelled = false, alerts: AlertInit[] = []) =>
      journey(
        [
          ride(line('S1', 'S'), 'Thun', call('Bern', 1, undefined, dep), call('Thun', 9, dep + min * 60), {
            cancelled,
          }),
        ],
        alerts,
        id,
      );
    const night = async (pages: Journey[][], walkOnly?: Journey) => {
      asks.length = 0;
      planHandler = async (req) => (
        asks.push(req),
        create(PB.PlanResponseSchema, {
          journeys: pages[asks.length - 1] || [],
          walkOnly,
          earlier: 'e',
          tookMs: 1,
          realtime: true,
        })
      );
      const { last, walk: onFoot } = await lastConnection([7.44, 46.95], { lngLat: [7.63, 46.75] }, '2027-01-15');
      return [last?.id ?? null, onFoot?.id ?? null, asks.length];
    };
    const s = go('s', at('23:47', '2027-01-15'), 32),
      first = go('first', at('04:20'), 25),
      bus = go('bus', at('02:10'), 56);
    eq(
      ['16:59', '17:00', '23:59'].map((t) => eveningOf(at(t) * 1000)),
      [null, '2027-01-16', '2027-01-16'],
    );
    eq(
      ['00:00', '03:59', '04:00'].map((t) => eveningOf(at(t) * 1000)),
      ['2027-01-15', '2027-01-15', null],
      'past midnight: still the evening before',
    );
    eq(await night([[s, bus, first]]), ['bus', null, 1], 'a night bus counts, the first train does not');
    eq([asks[0].time, asks[0].arriveBy], [at('05:00'), true], 'asked: home by 05:00 the next morning');
    eq(await night([[s, go('wait', at('00:40'), 230)]]), ['s', null, 1], 'a night at a station');
    eq(
      await night([
        [
          s,
          go('off', at('00:10'), 30, true),
          go('miss', at('00:15'), 30, false, [{ kind: AlertKind.MISSED_CONNECTION, severity: AlertSeverity.SEVERE }]),
        ],
      ]),
      ['s', null, 1],
      'cancelled, missed',
    );
    eq(await night([[first], [s]]), ['s', null, 2], 'only first trains: the page before them');
    eq(await night([[first], [go('second', at('04:10'), 25)], [s]]), ['s', null, 3], 'two pages of first trains');
    eq(
      await night([[first], [go('before', at('22:00', '2027-01-14'), 30)], [s]]),
      [null, null, 2],
      'none that evening, only the day before: no further',
    );
    const walked = journey(
      [
        walk(WalkKind.ACCESS, at('03:55'), 1200),
        ride(line('S1', 'S'), 'Thun', call('Bern', 1, undefined, at('04:15')), call('Thun', 9, at('04:40'))),
      ],
      [],
      'walked',
    );
    eq(await night([[s, walked]]), ['s', null, 1], 'the walk to the first train begins before 04:00');
    eq(await night([[go('off', at('00:10'), 30, true)], [s]]), ['s', null, 2], 'all cancelled: the page before them');
    eq(await night([[go('yesterday', at('22:00', '2027-01-14'), 30)]]), [null, null, 1], 'none that evening');
    eq(await night([[s]], journey([walk(WalkKind.DIRECT, at('04:40'), 900)], [], 'w')), ['s', 'w', 1], 'on foot');
  },
);
finish('engine_journeys');
