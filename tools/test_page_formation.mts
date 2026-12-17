// Train formation parsing, coach selection, door-to-door coach chaining, train/tram/bus
// station layout, occupancy fallback, and formation publication time tests.
//
//   node tools/test_page_formation.mts
import { mock } from 'node:test';
import { create } from '@bufbuild/protobuf';
import { Code } from '@connectrpc/connect';
import { FormationSchema, type Formation } from '../src/gen/kante/v1/engine_pb.js';
import {
  coachesFor, evuOf, loadTrain, parseFormation, parseTripFormation, publishedFrom, sectorList,
  type RideEnd, type Station3DTrain, type TrainCoach, type TrainEngine, type TripFormationStop,
} from '../src/train-formation.ts';
import { FILLER, layoutAtStop, layoutTrain } from '../src/train-layout.ts';
import { doorsOf, pickCoach, planCoach, planNearestDoor } from '../src/coach-plan.ts';
import { StationRoute as SR } from '../src/station-route.ts';
import { assert, eq, finish, group, loadStation, test, testAsync } from './test-util.mts';

// ---- Formation fixture helper (formations_full v2 -> engine Formation) ----
interface FStop { uic?: number | string; name?: string }
interface FVehicle {
  position?: number; number?: number | null;
  vehicleIdentifier?: { typeCodeName?: string; evn?: string };
  formationVehicleAtScheduledStops?: { stopPoint?: FStop; sectors?: string; track?: string }[];
  vehicleProperties?: {
    fromStop?: FStop; toStop?: FStop; length?: number; number1class?: number; number2class?: number;
    numberRestaurantSpace?: number; numberBeds?: number; bikePlatform?: boolean; numberBikeHooks?: number;
    lowFloorTrolley?: boolean; closed?: boolean; trolleyStatus?: string;
    accessibilityProperties?: { numberWheelchairSpaces?: number };
    pictoProperties?: {
      wheelchairPicto?: boolean; bikePicto?: boolean; strollerPicto?: boolean;
      familyZonePicto?: boolean; businessZonePicto?: boolean;
    };
  };
}
interface FormationAnswer {
  formationsAtScheduledStops?: {
    scheduledStop?: { stopPoint?: FStop };
    formationShort?: {
      vehicleGoals?: { fromVehicleAtPosition?: number; toVehicleAtPosition?: number; destinationStopPoint?: FStop }[];
    };
  }[];
  formations?: { formationVehicles?: FVehicle[] }[];
}

function fromService(json: FormationAnswer): Formation {
  const num = (v: unknown) => {
    const n = typeof v === 'string' ? Number(v.trim()) : typeof v === 'number' ? v : NaN;
    return Number.isFinite(n) ? n : 0;
  };
  const uint = (v: unknown) => Math.max(0, Math.floor(num(v)));
  const txt = (v: unknown) => (typeof v === 'string' ? v : typeof v === 'number' ? String(v) : '');
  return create(FormationSchema, {
    stops: (json.formationsAtScheduledStops || []).map((f) => ({
      uic: txt(f.scheduledStop?.stopPoint?.uic),
      goals: (f.formationShort?.vehicleGoals || []).map((g) => ({
        fromPosition: uint(g.fromVehicleAtPosition),
        toPosition: uint(g.toVehicleAtPosition),
        destination: txt(g.destinationStopPoint?.name),
      })),
    })),
    vehicles: (json.formations || []).flatMap((f) => f.formationVehicles || []).map((x) => {
      const p = x.vehicleProperties || {}, pic = p.pictoProperties || {};
      return {
        position: uint(x.position), number: uint(x.number) || undefined,
        typeCode: txt(x.vehicleIdentifier?.typeCodeName), evn: txt(x.vehicleIdentifier?.evn),
        stops: (x.formationVehicleAtScheduledStops || []).map((a) => ({ uic: txt(a.stopPoint?.uic), sectors: txt(a.sectors) })),
        fromUic: txt(p.fromStop?.uic), toUic: txt(p.toStop?.uic), lengthM: num(p.length),
        seatsFirst: uint(p.number1class), seatsSecond: uint(p.number2class),
        restaurantPlaces: uint(p.numberRestaurantSpace), beds: uint(p.numberBeds),
        bikePlatform: !!p.bikePlatform, bikeHooks: uint(p.numberBikeHooks),
        lowFloor: !!p.lowFloorTrolley, closed: !!p.closed, status: txt(p.trolleyStatus),
        wheelchairSpaces: uint(p.accessibilityProperties?.numberWheelchairSpaces),
        wheelchair: !!pic.wheelchairPicto, bike: !!pic.bikePicto, stroller: !!pic.strollerPicto,
        family: !!pic.familyZonePicto, business: !!pic.businessZonePicto,
      };
    }),
  });
}

const dist = (a: XY, b: XY) => Math.hypot(a[0] - b[0], a[1] - b[1]);
const secsOf = (m: StationModel, ref: string) => [...new Set(m.sectors!.filter((s) => s.ref === ref).map((s) => s.name))].sort();
const models: Record<string, StationModel> = {};
const loadModel = (key: string) => (models[key] ??= loadStation(key + '.js'));

// ─── Formation parsing, coachesFor, occupancy & publishedFrom ───────────────
group('Train formation parsing & coach selection');
test('sectorList, evuOf, parseFormation, parseTripFormation, shortKind, coachesFor & publishedFrom', () => {
  const secCases: [string, string[]][] = [
    ['A-D', ['A', 'B', 'C', 'D']], ['AB', ['A', 'B']], ['A,B', ['A', 'B']], ['c–e', ['C', 'D', 'E']],
    ['D-A', ['A', 'B', 'C', 'D']], ['BA', ['A', 'B']], ['N/A', []], ['', []],
  ];
  for (const [s, want] of secCases) eq(sectorList(s), want);

  const evuCases: [string, string | null][] = [
    ['Schweizerische Bundesbahnen SBB', 'SBBP'], ['SBB', 'SBBP'], ['BLS AG (bls)', 'BLSP'],
    ['Schweizerische Südostbahn (sob)', 'SOB'], ['THURBO', 'THURBO'], ['Rhätische Bahn', 'RhB'],
    ['Zentralbahn', 'ZB'], ['Oensingen-Balsthal-Bahn', 'OeBB'],
    ['Österreichische Bundesbahnen', null], ['ÖBB', null], ['Regionalverkehr Bern-Solothurn', null], ['', null],
  ];
  for (const [op, want] of evuCases) eq(evuOf(op), want);

  const BERN = { uic: 8507000, name: 'Bern' }, OLTEN = { uic: 8500218, name: 'Olten' }, ZH = { uic: 8503000, name: 'Zürich HB' };
  const veh = (position: number, sectors: string, props: NonNullable<FVehicle['vehicleProperties']>, type = 'IC2000'): FVehicle => ({
    position, number: position, vehicleIdentifier: { typeCodeName: type, evn: 'x' + position },
    formationVehicleAtScheduledStops: [{ stopPoint: BERN, sectors }, { stopPoint: OLTEN, sectors: 'N/A' }],
    vehicleProperties: props,
  });
  const ANSWER: FormationAnswer = {
    formationsAtScheduledStops: [{
      scheduledStop: { stopPoint: BERN },
      formationShort: {
        vehicleGoals: [
          { fromVehicleAtPosition: 1, toVehicleAtPosition: 3, destinationStopPoint: OLTEN },
          { fromVehicleAtPosition: 4, toVehicleAtPosition: 6, destinationStopPoint: { uic: 8500010, name: 'Basel SBB' } },
        ],
      },
    }],
    formations: [
      {
        formationVehicles: [
          veh(2, 'A,B', { number1class: 60, length: 26.8 }),
          veh(1, 'A', { length: 18.5 }, 'Re460'),
          veh(3, 'B', { number2class: 30, numberRestaurantSpace: 40 }),
          veh(4, 'C', { number2class: 110, pictoProperties: { wheelchairPicto: true } }),
          veh(5, 'C', { number2class: 110, closed: true }),
          veh(6, 'D', { number1class: 20, number2class: 80, trolleyStatus: 'Deklassiert', pictoProperties: { bikePicto: true } }),
        ],
      },
      {
        formationVehicles: [
          veh(4, 'C', { number2class: 110 }),
          { position: 7, vehicleIdentifier: { evn: 'x7' }, formationVehicleAtScheduledStops: [{ stopPoint: OLTEN, sectors: 'A' }] },
        ],
      },
    ],
  };
  const cs = parseFormation(fromService(ANSWER), '8507000')!;
  eq(cs.map((c) => c.pos), [1, 2, 3, 4, 5, 6]);
  eq(cs.map((c) => c.kind), ['loco', 'coach', 'restaurant', 'coach', 'coach', 'coach']);
  eq(cs.map((c) => c.cls), [null, 1, 2, 2, 2, 12]);
  assert(
    cs[1].sectors.join() === 'A,B' && cs[0].len === 18.5 && cs[4].closed && !cs[3].closed
      && cs[5].declassed && cs[5].bike && cs[3].wheelchair,
    'coach props',
  );
  eq(cs.map((c) => c.goesTo), ['Olten', 'Olten', 'Olten', 'Basel SBB', 'Basel SBB', 'Basel SBB']);
  eq([parseFormation(fromService(ANSWER), '8503000'), parseFormation(null, '8507000'), parseFormation(fromService({}), '8507000')], [null, null, null]);

  // turning / leaving coaches
  const at = (sectors: string, from: number, to: number) => ({
    formationVehicleAtScheduledStops: [{ stopPoint: BERN, sectors }],
    vehicleProperties: { number2class: 100, fromStop: { uic: from }, toStop: { uic: to } },
  });
  const turn: FormationAnswer = {
    formations: [
      {
        formationVehicles: [
          { position: 1, vehicleIdentifier: { evn: 'a' }, ...at('A', 8500218, 8507000) },
          { position: 2, vehicleIdentifier: { evn: 'b' }, ...at('B', 8500218, 8507000) },
          { position: 3, vehicleIdentifier: { evn: 'c' }, ...at('C', 8500218, 8507000) },
        ],
      },
      {
        formationVehicles: [
          { position: 1, vehicleIdentifier: { evn: 'b' }, ...at('B', 8507000, 8500010) },
          { position: 2, vehicleIdentifier: { evn: 'a' }, ...at('A', 8507000, 8500010) },
        ],
      },
    ],
  };
  eq(parseFormation(fromService(turn), 8507000)!.map((c) => c.pos + c.sectors.join('')), ['1B', '2A']);
  eq(parseFormation(fromService(turn), 8507000, null, true)!.map((c) => c.pos + c.sectors.join('')), ['1A', '2B', '3C']);

  // shared EVN unit & journey leg scoping
  const part = (position: number, type: string, sectors: string, seats: number): FVehicle => ({
    position, vehicleIdentifier: { typeCodeName: type, evn: '94 85 7 526 803-2' },
    formationVehicleAtScheduledStops: [{ stopPoint: BERN, sectors }],
    vehicleProperties: { number2class: seats, fromStop: BERN, toStop: OLTEN },
  });
  const unitAns: FormationAnswer = {
    formationsAtScheduledStops: [{ scheduledStop: { stopPoint: BERN } }, { scheduledStop: { stopPoint: OLTEN } }],
    formations: [{
      formationVehicles: [
        part(1, 'Bt526 AKL(F)', 'C', 56), part(2, 'Re526 AKL(.)', 'C', 0),
        part(3, 'B526 AKL(F)', 'B,C', 56), part(4, 'ABt526 AKL(F)', 'B', 34),
      ],
    }],
  };
  const unit = parseFormation(fromService(unitAns), 8507000, 8500218)!;
  eq(unit.map((c) => `${c.pos}${c.kind[0]}${c.sectors.join('')}`), ['1cC', '2lC', '3cBC', '4cB']);
  eq(new Set(unit.map((c) => c.id)).size, 4);

  const legV = (position: number, evn: string, from: FStop, to: FStop, stops: [FStop, string][]): FVehicle => ({
    position, vehicleIdentifier: { evn },
    formationVehicleAtScheduledStops: stops.map(([stopPoint, sectors]) => ({ stopPoint, sectors })),
    vehicleProperties: { number2class: 80, fromStop: from, toStop: to },
  });
  const two: FormationAnswer = {
    formationsAtScheduledStops: [{ scheduledStop: { stopPoint: BERN } }, { scheduledStop: { stopPoint: OLTEN } }, { scheduledStop: { stopPoint: ZH } }],
    formations: [
      {
        formationVehicles: [
          legV(1, 'a', BERN, OLTEN, [[BERN, 'A'], [OLTEN, 'A'], [ZH, 'A']]),
          legV(2, 'b', BERN, OLTEN, [[BERN, 'B'], [OLTEN, 'B'], [ZH, 'B']]),
        ],
      },
      {
        formationVehicles: [
          legV(1, 'c', OLTEN, ZH, [[BERN, 'A'], [OLTEN, 'A'], [ZH, 'C']]),
          legV(2, 'd', OLTEN, ZH, [[BERN, 'B'], [OLTEN, 'B'], [ZH, 'D']]),
          legV(3, 'a', OLTEN, ZH, [[OLTEN, 'C'], [ZH, 'E']]),
          legV(4, 'b', OLTEN, ZH, [[OLTEN, 'D'], [ZH, 'F']]),
        ],
      },
    ],
  };
  eq(parseFormation(fromService(two), 8507000)!.map((c) => c.id + c.sectors.join('')), ['aA', 'bB']);
  eq(parseFormation(fromService(two), 8503000, null, true)!.map((c) => c.id + c.sectors.join('')), ['cC', 'dD', 'aE', 'bF']);
  eq(parseFormation(fromService(two), 8507000, 8503000)!.map((c) => c.reaches), [null, null]);

  // parseTripFormation (opendata)
  const tc = (position: number, sector: string, number: string | null, type: string, classes: number[], offers: string[] = []) =>
    ({ position, sector, number, type, classes, offers, closed: false });
  const TRIP: TripFormationStop[] = [
    {
      station: { id: '8507493' },
      coaches: [
        tc(1, 'A', null, 'locomotive', []), tc(2, 'B', '1', 'coach', [1], ['wheelchair', 'business']),
        tc(3, 'C', '2', 'coach', [2]), tc(4, 'D', '3', 'family', [2]),
      ],
      destinations: [{ id: '8500010', name: 'Basel SBB', fromPosition: 1, toPosition: 4 }],
    },
    {
      station: { id: '8507000' },
      coaches: [
        tc(1, 'A', '3', 'family', [2]), tc(2, 'B', '2', 'coach', [2]),
        tc(3, 'C', '1', 'coach', [1], ['wheelchair']), tc(4, 'D', null, 'locomotive', []), tc(5, 'E', '9', 'parked', []),
      ],
      destinations: [
        { id: '8500010', name: 'Basel SBB', fromPosition: 1, toPosition: 3 },
        { id: '8501609', name: 'Brig', fromPosition: 4, toPosition: 5 },
      ],
    },
    { station: { id: '8500010' }, coaches: [tc(1, 'D', '3', 'family', [2]), tc(2, 'C', '2', 'coach', [2]), tc(3, 'B', '1', 'coach', [1])] },
  ];
  const tf1 = parseTripFormation(TRIP, '8507493', '8500010')!;
  eq(tf1.map((c) => `${c.pos}${c.sectors.join('')}${c.cls ?? '-'}${c.kind[0]}`), ['1A-l', '2B1c', '3C2c', '4D2c']);
  eq(tf1.map((c) => c.reaches), [true, true, true, true]);
  eq(tf1.map((c) => c.id), ['pos:1@8507493', 'no:1', 'no:2', 'no:3']);
  assert(tf1[1].wheelchair && tf1[1].business && tf1[3].family && tf1[0].len === 18.5 && tf1[1].len === 26.5, 'trip props');

  const tfB = parseTripFormation(TRIP, 8507000, 8500010)!;
  eq(tfB.map((c) => c.id), ['no:3', 'no:2', 'no:1', 'pos:4@8507000', 'no:9']);
  eq(tfB.map((c) => c.reaches), [true, true, true, null, false]);
  eq(tfB.map((c) => c.goesTo), ['Basel SBB', 'Basel SBB', 'Basel SBB', 'Brig', 'Brig']);
  assert(tfB[4].closed && tfB[4].kind === 'other', 'parked closed');
  eq(coachesFor(tfB, 1, false), { picks: [2], missing: null });
  eq(parseTripFormation(TRIP, 8507000, 8501609)!.map((c) => c.reaches), [null, null, null, true, true]);
  eq(parseTripFormation(TRIP, '8507000', '8509000')!.map((c) => c.reaches), [null, null, null, null, null]);
  eq([parseTripFormation(TRIP, '8503000'), parseTripFormation(null, '8507000')], [null, null]);

  // stop-based shortKind
  const sv = (
    position: number, shortKind: string, fromUic: string, toUic: string,
    stops: [string, string][], extra: Record<string, unknown> = {},
  ) => ({ position, shortKind, fromUic, toUic, stops: stops.map(([uic, sectors]) => ({ uic, sectors })), ...extra });
  const SHORT = create(FormationSchema, {
    stops: [
      { uic: '8507000', goals: [{ fromPosition: 1, toPosition: 2, destination: 'Spiez' }, { fromPosition: 3, toPosition: 4, destination: 'Interlaken Ost' }] },
      { uic: '8507100', goals: [{ fromPosition: 3, toPosition: 4, destination: 'Interlaken Ost' }, { fromPosition: 1, toPosition: 2, destination: 'Spiez' }] },
      { uic: '8507483' }, { uic: '8507492' },
    ],
    vehicles: [
      sv(1, 'LK', '8507000', '8507483', [['8507000', 'A'], ['8507100', 'E']]),
      sv(2, '1', '8507000', '8507483', [['8507000', 'A'], ['8507100', 'E']], { number: 11 }),
      sv(3, '2', '8507000', '8507483', [['8507000', 'B'], ['8507100', 'D']], { number: 12, wheelchair: true, lowFloor: true }),
      sv(4, '2', '8507000', '8507483', [['8507000', 'B'], ['8507100', 'D']], { number: 13 }),
      sv(1, '2', '8507483', '8507492', [['8507483', 'A']], { number: 13 }),
      sv(2, '2', '8507483', '8507492', [['8507483', 'A']], { number: 12, closed: true, wheelchair: true, lowFloor: true }),
    ],
  });
  const sb = parseFormation(SHORT, '8507000', '8507100')!;
  eq(sb.map((c) => `${c.pos}${c.sectors.join('')}${c.cls ?? '-'}${c.kind[0]}`), ['1A-l', '2A1c', '3B2c', '4B2c']);
  eq(sb.map((c) => c.id), ['pos:1', 'no:11', 'no:12', 'no:13']);
  eq(sb.map((c) => c.goesTo), ['Spiez', 'Spiez', 'Interlaken Ost', 'Interlaken Ost']);
  assert(sb[2].wheelchair && sb[2].lowFloor && sb[1].len === 26.5 && sb[0].len === 18.5, 'shortKind props');
  eq(coachesFor(sb, 1, false), { picks: [1], missing: null });
  eq(parseFormation(SHORT, '8507100')!.map((c) => `${c.id}${c.sectors.join('')}`), ['pos:1E', 'no:11E', 'no:12D', 'no:13D']);
  eq(parseFormation(SHORT, '8507483')!.map((c) => `${c.id}${c.closed ? '-' : ''}`), ['no:13', 'no:12-']);
  const allKinds = ['12', 'FA', 'K', 'CC', 'WL', 'WR', 'W1', 'W2', 'D', '?'].map((k, i) => ({
    position: i + 1, shortKind: k, stops: [{ uic: '1', sectors: 'A' }],
  }));
  eq(
    parseFormation(create(FormationSchema, { vehicles: allKinds }), '1')!.map((c) => `${c.kind}:${c.cls ?? '-'}`),
    ['coach:12', 'coach:2', 'other:-', 'sleeper:2', 'sleeper:-', 'restaurant:-', 'restaurant:1', 'restaurant:2', 'luggage:-', 'other:-'],
  );

  // coachesFor & split trains
  const SPLIT: FormationAnswer = JSON.parse(JSON.stringify(ANSWER));
  for (const v of SPLIT.formations![0].formationVehicles!) {
    if ((v.position || 0) >= 4) {
      v.formationVehicleAtScheduledStops!.push({ stopPoint: { uic: 8500010, name: 'Basel SBB' }, sectors: 'N/A' });
    }
  }
  const pos = (arr: TrainCoach[], r: { picks: number[] }) => r.picks.map((i) => arr[i].pos);
  const plainCs = parseFormation(fromService(ANSWER), 8507000)!.map((c) => ({ ...c, goesTo: null }));
  eq(pos(plainCs, coachesFor(plainCs, 1, false)), [2, 6]);
  eq(pos(plainCs, coachesFor(plainCs, 2, false)), [4, 6]);
  eq(pos(plainCs, coachesFor(plainCs, 2, true)), [4]);
  eq(coachesFor(plainCs.filter((c) => c.cls === 2 && c.kind === 'coach'), 1, false), { picks: [], missing: 'class' });
  eq(coachesFor(plainCs, 1, true), { picks: [], missing: 'wheelchair' });
  const toBasel = parseFormation(fromService(SPLIT), 8507000, 8500010)!;
  eq(toBasel.map((c) => c.reaches), [false, false, false, true, true, true]);
  eq(pos(toBasel, coachesFor(toBasel, 2, false)), [4, 6]);
  eq(pos(toBasel, coachesFor(toBasel, 1, false)), [6]);
  const toOlten = parseFormation(fromService(SPLIT), 8507000, 8500218)!;
  eq(pos(toOlten, coachesFor(toOlten, 1, false)), [2, 6]);
  const unk = parseFormation(fromService(SPLIT), 8507000, 8503000)!;
  assert(unk.every((c) => c.reaches === null), 'unknown split reaches');
  eq(coachesFor(unk, 2, false), { picks: [], missing: 'portion' });

  // publishedFrom
  const dep = Date.parse('2026-12-11T13:08:00+01:00') / 1000;
  const hm = (iso: string | null) =>
    (iso ? new Date(iso).toLocaleTimeString('de-CH', { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' }) : null);
  eq(hm(publishedFrom('2026-12-11T16:08:00+0100', dep)), '10:08');
  eq(publishedFrom('2026-12-11T10:08:00+0100', dep), '2026-12-11T10:08:00+0100');
  eq([publishedFrom('2026-12-11T23:00:00+0100', dep), publishedFrom(null, dep), publishedFrom('nonsense', dep)], [null, null, null]);
  eq(publishedFrom('2026-12-11T16:08:00+0100', null), '2026-12-11T16:08:00+0100');
});

await testAsync('loadTrain occupancy from engine vs transport.opendata.ch fallback', async () => {
  const prevFetch = globalThis.fetch, asked: string[] = [];
  globalThis.fetch = (async (url: string) => {
    asked.push(url);
    return new Response(JSON.stringify({
      stationboard: [{
        name: '20900',
        stop: { departure: new Date(1_797_000_000e3).toISOString(), prognosis: { capacity1st: 1, capacity2nd: 3 } },
      }],
    }));
  }) as typeof fetch;
  try {
    const end = (uic: string): RideEnd => ({ uic, ref: '7', sectors: 'A-D', name: 'Bern', key: null, walk: null, ll: null, heading: null });
    const tr = (n: string, occupancy?: Station3DTrain['occupancy']): Station3DTrain => ({
      id: 'trip-' + n, mode: 'train', role: 'board', board: end('8507000'), alight: end('8503000'), through: true,
      number: n, operator: 'Unknown Railway', category: 'IC', line: 'IC8', headsign: 'Zürich HB',
      date: '2026-12-10', dep: 1_797_000_000, uic: '8507000', ref: '7', sectors: 'A-D',
      ...(occupancy !== undefined ? { occupancy } : {}),
    });
    const eng = (has: string[]): TrainEngine => ({ base: '', formation: () => Promise.reject(new Error('none')), has: (f) => has.includes(f) });
    const a = await loadTrain(tr('900', { first: 2, second: null }), eng(['occupancy']));
    eq([a.crowd, a.crowdVia, asked.length], [{ first: 2, second: null }, undefined, 0]);
    const b = await loadTrain(tr('20900', null), eng([]));
    eq([b.crowd, b.crowdVia, asked.length], [{ first: 1, second: 3 }, 'transport.opendata.ch', 1]);
    const c = await loadTrain({ ...tr('20900', null), id: 'trip-20900-tpf' }, eng(['occupancy']));
    eq([c.crowd, c.crowdVia, asked.length], [{ first: 1, second: 3 }, 'transport.opendata.ch', 1]);
  } finally {
    globalThis.fetch = prevFetch;
  }
});

// ─── Layout along platforms & coach planning ────────────────────────────────
group('Train/tram/bus layout & door-to-door coach planning');
const mkCoach = (pos: number, sectors: string[], kind: TrainCoach['kind'] = 'coach', len = 26.8, id = 'c' + pos): TrainCoach => ({
  pos, number: pos, sectors, cls: kind === 'coach' ? 2 : null, kind, len, closed: false, declassed: false,
  wheelchair: false, bike: false, stroller: false, family: false, business: false, lowFloor: false, goesTo: null, reaches: null, id,
});

test('layoutTrain across 7 real stations, layoutAtStop tram/bus & pickCoach', () => {
  for (const [key, ref] of [['bern', '7'], ['zurich', '3'], ['basel', '1'], ['wankdorf', '1']] as const) {
    const model = loadModel(key), names = secsOf(model, ref);
    const cs = [
      mkCoach(1, [names[0]], 'loco', 18.5), mkCoach(2, [names[0]]), mkCoach(3, [names[1]]),
      mkCoach(4, [names[1]]), mkCoach(5, [names[2]]), mkCoach(6, [names[2]]),
    ];
    const L = layoutTrain(model, ref, { coaches: cs, sectors: [] })!;
    assert(L && !L.guessed && L.cars.length === cs.length, `${key} ${ref} laid out`);
    for (let i = 0; i + 1 < L.cars.length; i++) assert(Math.abs(L.cars[i].s1 - L.cars[i + 1].s0) < 0.01, 'contiguous');
    for (const c of L.cars) {
      assert(Math.abs(c.s1 - c.s0 - c.coach!.len) < 0.01, 'coach len');
      const sec = L.sectors.find((s) => s.name === c.coach!.sectors[0])!, mid = (c.s0 + c.s1) / 2;
      const lo = Math.min(sec.s0, sec.s1), hi = Math.max(sec.s0, sec.s1), slack = (hi - lo) / 2 + 15;
      assert(mid > lo - slack && mid < hi + slack, 'in sector');
    }
    const ord = JSON.stringify(L.cars.map((c) => c.coach!.pos));
    assert(ord === '[1,2,3,4,5,6]' || ord === '[6,5,4,3,2,1]', 'order');
    const sm = L.sectors[0], loco = L.cars.find((c) => c.coach!.kind === 'loco')!;
    assert(
      dist(L.at((sm.s0 + sm.s1) / 2), sm.mid) < 0.01 && Math.abs(Math.hypot(L.side[0], L.side[1]) - 1) < 1e-6
        && loco.noseA && loco.noseB && [L.cars[0], L.cars.at(-1)!].filter((c) => c !== loco).every((c) => c.noseA || c.noseB),
      'geometry & cabs',
    );
    const Lf = layoutTrain(model, ref, { coaches: null, sectors: names.slice(0, 2) })!;
    const sa = Lf.sectors.find((s) => s.name === names[0])!, sb = Lf.sectors.find((s) => s.name === names[1])!;
    const lo = Math.min(sa.s0, sa.s1, sb.s0, sb.s1), hi = Math.max(sa.s0, sa.s1, sb.s0, sb.s1);
    assert(
      Lf.cars.length >= 2 && Math.abs(Lf.cars[0].s0 - lo) < 0.01 && Math.abs(Lf.cars.at(-1)!.s1 - hi) < 0.01
        && Lf.cars.every((c, i) => c.coach === null && c.idx === FILLER + i),
      'sector fillers',
    );
  }
  for (const key of ['zurich', 'basel', 'luzern', 'lausanne', 'geneve', 'bern', 'wankdorf']) {
    const model = loadModel(key);
    for (const ref of [...new Set(model.sectors!.map((s) => s.ref))]) {
      const names = secsOf(model, ref);
      const cs = Array.from({ length: 12 }, (_, i) => mkCoach(i + 1, [names[Math.min(names.length - 1, Math.floor(i * names.length / 12))]]));
      const L = layoutTrain(model, ref, { coaches: cs, sectors: [] });
      if (!L) continue;
      assert(Math.abs(Math.min(...L.sectors.map((s) => Math.min(s.s0, s.s1)))) < 0.01, `${key} ${ref} starts at 0`);
      for (const c of L.cars) assert(Math.abs(dist(c.a, c.b) - 26.8) < 3, `${key} ${ref} coach len`);
    }
  }
  eq(layoutTrain(loadModel('bern'), '999', { coaches: null, sectors: ['A'] }), null);

  eq(pickCoach([{ id: 'a', inS: 100, outS: 50 }, { id: 'b', inS: 60, outS: 60 }, { id: 'c', inS: 30, outS: 200 }]), 'b');
  eq(pickCoach([{ id: 'a', inS: 100, outS: null }, { id: 'b', inS: 60, outS: null }]), 'b');
  eq(pickCoach([{ id: 'a', inS: 10, outS: Infinity }, { id: 'b', inS: 60, outS: 60 }]), 'b');
  eq(pickCoach([{ id: 'a', inS: Infinity, outS: 1 }]), null);
  eq(pickCoach([{ id: 'a', inS: 50, outS: 50 }, { id: 'b', inS: 40, outS: 60 }]), 'b');

  // router { stop: { at } } & layoutAtStop tram/bus
  const bern = loadModel('bern'), zurich = loadModel('zurich');
  const Lb = layoutTrain(bern, '7', { coaches: null, sectors: ['C', 'D', 'E'] })!;
  const st7 = bern.stops!.find((s) => s.mode === 'train' && s.ref === '7')!;
  for (const c of Lb.cars) {
    const p = Lb.at((c.s0 + c.s1) / 2), xy: XY = [p[0] + Lb.side[0] * 2.6, p[1] + Lb.side[1] * 2.6];
    const r = SR.route(bern, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: st7.uic, ref: '7', at: xy } }, {})!;
    assert(r.toAt && dist(r.points.at(-1)! as unknown as XY, xy) < 9, 'door routed');
  }
  const fb = SR.route(bern, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: st7.uic, ref: '7', at: [0, 0], sector: 'D' } }, {})!;
  assert(!fb.toAt && fb.toSectors?.[0] === 'D', 'sector fallback');

  const tramStop = zurich.stops!.find((s) => s.mode === 'tram')!;
  const Lt = layoutAtStop(zurich, 'tram', { uic: tramStop.uic, ref: tramStop.ref || '', ll: SR.toLngLat(zurich, tramStop.xy), heading: 90 })!;
  const front = Lt.cars.at(-1)!.b, d = Lt.dir(0);
  const ahead = Math.max(0, ...(tramStop.nodes || []).map((n) => {
    const p = zurich.graph.nodes[n];
    return (p[0] - tramStop.xy[0]) * d[0] + (p[1] - tramStop.xy[1]) * d[1];
  }));
  const along = (front[0] - tramStop.xy[0]) * d[0] + (front[1] - tramStop.xy[1]) * d[1];
  assert(
    Lt.kind === 'tram' && Lt.cars.length === 4 && Math.abs(along - (ahead >= 10 ? ahead : 0)) < 8
      && d[0] * Math.sin(Math.PI / 2) + d[1] * Math.cos(Math.PI / 2) >= 0
      && Math.abs(Lt.cars[3].s1 - Lt.cars[0].s0 - 36) < 0.01,
    'tram layout',
  );
  const busStop = bern.stops!.find((s) => s.mode === 'bus' && s.ref === 'U')!;
  const Lbus = layoutAtStop(bern, 'bus', { uic: busStop.uic, ref: 'U', ll: null, heading: 0 })!;
  assert(
    Lbus.cars.length === 2 && Math.abs(dist(Lbus.cars[1].b, busStop.xy) - 1.7) < 0.01
      && layoutAtStop(bern, 'bus', { uic: busStop.uic, ref: 'U', ll: null, heading: null }) === null,
    'bus layout',
  );
});

await testAsync('planCoach single ride, optimality, wheelchair, chained transfers, retries & planNearestDoor', async () => {
  const BERN = 8507000, ZH = 8503000;
  const bern = loadModel('bern'), zurich = loadModel('zurich'), basel = loadModel('basel');
  const sB = secsOf(bern, '7'), sZ = secsOf(zurich, '7'), sB8 = secsOf(bern, '8'), sBs1 = secsOf(basel, '1');
  const veh = (i: number): FVehicle => ({
    position: i + 1, number: i === 0 ? 0 : i + 1,
    vehicleIdentifier: { evn: 'v' + i, typeCodeName: i === 0 ? 'Re460' : 'IC2000' },
    formationVehicleAtScheduledStops: [
      { stopPoint: { uic: BERN }, sectors: sB[Math.min(sB.length - 1, Math.floor(i * sB.length / 10))] },
      { stopPoint: { uic: ZH }, sectors: sZ[Math.min(sZ.length - 1, Math.floor((9 - i) * sZ.length / 10))] },
    ],
    vehicleProperties: i === 0 ? { length: 18.5 } : { length: 26.8, number1class: i < 3 ? 60 : 0, number2class: i >= 3 ? 110 : 0 },
  });
  const ANSWER: FormationAnswer = { formations: [{ formationVehicles: Array.from({ length: 10 }, (_, i) => veh(i)) }] };
  const engine: TrainEngine = { base: 'data:', formation: async () => fromService(ANSWER) };
  const mkEnd = (uic: number | string, ref: string, name: string, key: string, walk: RideEnd['walk']): RideEnd =>
    ({ uic: String(uic), ref, sectors: '', name, key, walk, ll: null, heading: null });
  const ride = (role: 'board' | 'alight', fromEnt: string, toEnt: string, id = 'ride1'): Station3DTrain => ({
    id, mode: 'train', role, through: true, number: '1083', operator: 'SBB', category: 'IC', line: 'IC1',
    headsign: 'Zürich HB', date: '2026-11-24', dep: null, uic: String(role === 'board' ? BERN : ZH), ref: '7',
    sectors: '', toUic: String(ZH), toName: 'Zürich HB',
    board: mkEnd(BERN, '7', 'Bern', 'bern', { entrance: fromEnt }),
    alight: mkEnd(ZH, '7', 'Zürich HB', 'zurich', { entrance: toEnt }),
  });
  const ctx = { engine, loadModel: async (k: string) => loadModel(k), router: () => SR, cls: 2 as const, prefs: {} };

  const pb = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz'), ctx))!;
  const pa = (await planCoach(ride('alight', 'Bahnhofplatz (main hall)', 'Bahnhofplatz'), ctx))!;
  assert(
    pb.coachId && pb.coachId === pa.coachId && /^v[3-9]$/.test(pb.coachId)
      && pb.board!.seconds! > 0 && pb.alight!.seconds! > 0 && pb.board!.door && pb.alight!.door,
    'same coach both ends',
  );
  eq(pb.weighed, ['in', 'out']);

  const best = pb.board!.seconds! + pb.alight!.seconds!, closed = new Set([pb.coachId!]);
  for (let round = 0; round < 4; round++) {
    const ans: FormationAnswer = JSON.parse(JSON.stringify(ANSWER));
    for (const v of ans.formations![0].formationVehicles!) {
      if (closed.has(v.vehicleIdentifier!.evn!)) v.vehicleProperties!.closed = true;
    }
    const req = { ...ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'closed-' + round), number: String(2000 + round) };
    const other = (await planCoach(req, { ...ctx, engine: { base: 'data:', formation: async () => fromService(ans) } }))!;
    assert(other.coachId && !closed.has(other.coachId) && other.board!.seconds! + other.alight!.seconds! >= best - 1, 'optimal coach');
    closed.add(other.coachId!);
  }
  assert(!!(await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Eingang Löwenplatz', 'r-b'), ctx))?.coachId, 'different exit');
  const pw = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'r-w'), { ...ctx, prefs: { wheelchair: true } }))!;
  eq([pw.coachId, pw.missing], [null, 'wheelchair']);

  const coaches = ANSWER.formations![0].formationVehicles!.map((v, i) =>
    mkCoach(i + 1, [v.formationVehicleAtScheduledStops![0].sectors!], i === 0 ? 'loco' : 'coach', i === 0 ? 18.5 : 26.8, 'v' + i),
  );
  const L7 = layoutTrain(bern, '7', { coaches, sectors: [] })!;
  eq(doorsOf(L7, 0).length, 0);
  const d4 = doorsOf(L7, 4);
  eq(d4.length, 2);
  for (const x of d4) {
    const dot = (x.xy[0] - x.inside[0]) * L7.side[0] + (x.xy[1] - x.inside[1]) * L7.side[1];
    assert(Math.abs(dist(x.xy, x.inside) - 2.6) < 0.01 && dot > 0, 'platform-side door');
  }

  // chained rides Zürich -> Bern -> Basel
  const coachAt = (i: number, stops: [number, string][], n: number): FVehicle => ({
    position: i + 1, number: i === 0 ? 0 : i + 1,
    vehicleIdentifier: { evn: 'w' + stops[0][0] + i, typeCodeName: i === 0 ? 'Re460' : 'IC2000' },
    formationVehicleAtScheduledStops: stops.map(([uic, s], k) => ({
      stopPoint: { uic }, sectors: s[Math.min(s.length - 1, Math.floor((k ? n - 1 - i : i) * s.length / n))],
    })),
    vehicleProperties: i === 0 ? { length: 18.5 } : { length: 26.8, number2class: 110 },
  });
  const A1: FormationAnswer = {
    formations: [{ formationVehicles: Array.from({ length: 8 }, (_, i) => coachAt(i, [[ZH, sZ.join('')], [BERN, sB.join('')]], 8)) }],
  };
  const A2: FormationAnswer = {
    formations: [{ formationVehicles: Array.from({ length: 8 }, (_, i) => coachAt(i, [[BERN, sB8.join('')], [8500010, sBs1.join('')]], 8)) }],
  };
  const eng2: TrainEngine = { base: 'data:', formation: async (_e, _d, t) => fromService(t === '4001' ? A2 : A1) };
  const r1 = (): Station3DTrain => ({
    ...ride('board', 'Bahnhofplatz', 'Bahnhofplatz', 'zb'), number: '3001', uic: String(ZH), toUic: String(BERN), headsign: 'Bern', toName: 'Bern',
    board: mkEnd(ZH, '7', 'Zürich HB', 'zurich', { entrance: 'Bahnhofplatz' }),
    alight: mkEnd(BERN, '7', 'Bern', 'bern', { stop: { uic: String(BERN), ref: '8' } }),
  });
  const r2 = (): Station3DTrain => ({
    ...ride('board', 'Bahnhofplatz', 'Bahnhofplatz', 'bb'), number: '4001', line: 'IC6', uic: String(BERN), ref: '8',
    toUic: '8500010', headsign: 'Basel SBB', toName: 'Basel SBB',
    board: mkEnd(BERN, '8', 'Bern', 'bern', { stop: { uic: String(BERN), ref: '7' } }),
    alight: mkEnd('8500010', '1', 'Basel SBB', 'basel', { entrance: basel.entrances![0].name }),
  });
  const c2 = { ...ctx, engine: eng2 }, chain = [r1(), r2()];
  const p1 = (await planCoach({ ...r1(), chain }, c2))!, p2 = (await planCoach({ ...r2(), chain }, c2))!;
  const p1a = (await planCoach({ ...r1(), role: 'alight', chain }, c2))!;
  assert(p1.coachId && p2.coachId && p1a.coachId === p1.coachId && p1.alight!.seconds != null && p1.alight!.seconds === p2.board!.seconds, 'chained agree');
  const s1 = (await planCoach({ ...r1(), id: 'zb-solo' }, c2))!, s2 = (await planCoach({ ...r2(), id: 'bb-solo' }, c2))!;
  const soloChange = SR.route(
    bern,
    { stop: { uic: String(BERN), ref: '7', at: s1.alight!.door!.xy, sector: s1.alight!.door!.sector } },
    { stop: { uic: String(BERN), ref: '8', at: s2.board!.door!.xy, sector: s2.board!.door!.sector } },
    {},
  )!;
  assert(p1.board!.seconds! + p1.alight!.seconds! + p2.alight!.seconds! <= s1.board!.seconds! + soloChange.seconds + s2.alight!.seconds! + 1, 'joint <= solo');

  const fast = p1.alight!.seconds!, stairs = Object.create(SR) as typeof SR;
  stairs.route = (m, a, b, pr) => {
    const r = SR.route(m, a, b, pr);
    return r && a?.stop?.ref === '7' && b?.stop?.ref === '8' && r.seconds <= fast + 0.5 ? { ...r, relaxed: ['stepFree' as const] } : r;
  };
  const chS = [{ ...r1(), id: 'zb-s' }, { ...r2(), id: 'bb-s' }];
  const q1 = (await planCoach({ ...chS[0], chain: chS }, { ...c2, router: () => stairs }))!;
  const q2 = (await planCoach({ ...chS[1], chain: chS }, { ...c2, router: () => stairs }))!;
  assert(q1.alight!.seconds === q2.board!.seconds && q1.alight!.seconds! > fast + 0.5 && q1.alight!.seconds! < 3600, 'avoids relaxed stairs');

  const chO = [{ ...r1(), id: 'zb-o', number: '3005' }, { ...r2(), id: 'bb-o', operator: 'Nowhere Rail' }];
  const firstP = planCoach({ ...chO[0], chain: chO }, c2);
  assert(!!(await firstP)?.coachId && planCoach({ ...chO[0], chain: chO }, c2) === firstP, 'memoized when partner unformed');

  let fail = true, asked = 0;
  const flaky: TrainEngine = {
    base: 'data:',
    formation: async (_e, _d, t) => {
      if (t === '4003') asked++;
      if (fail && t === '4003') throw new Error('network');
      return fromService(t === '4003' ? A2 : A1);
    },
  };
  const c3 = { ...ctx, engine: flaky }, chF = [{ ...r1(), id: 'zb-f', number: '3003' }, { ...r2(), id: 'bb-f', number: '4003' }];
  const nearest = () => planNearestDoor({ ...chF[1], chain: chF, board: { ...chF[1].board, via: { ...chF[0], role: 'alight' } } }, c3, [], null);
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    const a1 = await planCoach({ ...chF[0], chain: chF }, c3), a2 = await planCoach({ ...chF[1], chain: chF }, c3);
    assert(a1?.coachId && !a2, 'solo while partner fails');
    mock.timers.tick(100);
    await nearest();
    assert(asked <= 2, 'bounded retry');
    mock.timers.tick(3100);
    await nearest();
    fail = false;
    mock.timers.tick(3100);
    const b1 = (await planCoach({ ...chF[0], role: 'alight', chain: chF }, c3))!;
    const b2 = (await planCoach({ ...chF[1], chain: chF }, c3))!;
    assert(b1.alight!.seconds != null && b1.alight!.seconds === b2.board!.seconds, 'joint after recovery');

    let downAsked = 0;
    const down: TrainEngine = { base: 'data:', formation: async () => { downAsked++; throw new Error('network'); } };
    const chN = [{ ...r1(), id: 'zb-n', number: '3007' }, { ...r2(), id: 'bb-n', operator: 'Nowhere Rail' }];
    for (let i = 0; i < 3; i++) {
      await planCoach({ ...chN[1], chain: chN }, { ...ctx, engine: down });
      mock.timers.tick(3100);
    }
    eq(downAsked, 1);
  } finally {
    mock.timers.reset();
  }

  // planNearestDoor without formation
  const NOKEY: TrainEngine = {
    base: 'data:',
    formation: async () => { throw Object.assign(new Error('no key'), { reason: 'refused', code: Code.FailedPrecondition }); },
  };
  const Lf = layoutTrain(bern, '7', { coaches: null, sectors: sB.slice(0, 2) })!;
  const fd = doorsOf(Lf, Lf.cars[1].idx);
  assert(Lf.cars.length >= 2 && Lf.cars[0].idx === FILLER && fd.length >= 1 && fd.every((x) => x.s >= Lf.cars[1].s0 && x.s <= Lf.cars[1].s1), 'filler doors');
  const base = ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'r-near');
  const secs = ['A', 'B', 'C', 'D'].filter((s) => sB.includes(s));
  const tNear: Station3DTrain = { ...base, sectors: 'A-D', board: { ...base.board, sectors: 'A-D' } };
  const pn = (await planNearestDoor(tNear, { ...ctx, engine: NOKEY }, secs, null))!;
  assert(pn.nearest === 'sectors' && pn.board!.door && pn.board!.idx >= FILLER && secs.includes(pn.board!.door.sector!), 'nearest door in sectors');
  const laySecs = layoutTrain(bern, '7', { coaches: null, sectors: secs })!;
  for (const car of laySecs.cars) {
    for (const door of doorsOf(laySecs, car.idx)) {
      const r = SR.route(bern, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: String(BERN), ref: '7', at: door.xy, sector: door.sector } }, {});
      assert(!r || r.incomplete || r.seconds >= pn.board!.seconds! - 0.5, 'no door nearer');
    }
  }
  const arrPt = SR.route(bern, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: String(BERN), ref: '7' } }, {})!.points.at(-1)!;
  const qa = (await planNearestDoor({ ...tNear, id: 'r-near2' }, { ...ctx, engine: NOKEY }, [], [arrPt[0], arrPt[1]]))!;
  assert(qa.nearest === 'arrival' && !!qa.lay?.maxLen && dist(qa.board!.door!.xy, [arrPt[0], arrPt[1]]) < 60, 'arrival fallback');
  eq(await planNearestDoor({ ...tNear, role: 'alight' }, ctx, secs, null), null);
});

finish('page_formation');
process.exit(0);
