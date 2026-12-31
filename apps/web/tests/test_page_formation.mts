// Train formation parsing, coach selection, door-to-door coach chaining, station layout, occupancy and missing-data tests.
import { loadRules } from '../src/rules.ts';
import { parseTripFormation, type TripFormationStop } from '../../../tools/formation-reference.mts';
import { withRules } from './test-util.mts';
withRules();
await loadRules();
import { mock } from 'node:test';
import { create } from '@bufbuild/protobuf';
import { Code } from '@connectrpc/connect';
import { FormationSchema, type Formation } from '../src/gen/kante/v1/engine_pb.js';
import {
  coachesFor,
  coachesAt,
  sectionSectors,
  evuOf,
  formationFor,
  loadTrain,
  parseFormation,
  sectorList,
  type RideEnd,
  type Station3DTrain,
  type TrainCoach,
  type TrainEngine,
} from '../src/train-formation.ts';
import { doorsOf, layoutAtStop, layoutTrain, pickCoach, planCoach, planNearestDoor } from '../src/train-layout.ts';
import { StationRoute as SR, type StationDoorWalk } from '../src/station-route.ts';
import { assert, eq, finish, group, loadStation, test, testAsync, withGlobals } from './test-util.mts';

type FStop = { uic?: number | string; name?: string };
type FGoal = { fromVehicleAtPosition?: number; toVehicleAtPosition?: number; destinationStopPoint?: FStop };
type FProps = {
  fromStop?: FStop;
  toStop?: FStop;
  length?: number;
  number1class?: number;
  number2class?: number;
  numberRestaurantSpace?: number;
  numberBeds?: number;
  bikePlatform?: boolean;
  numberBikeHooks?: number;
  lowFloorTrolley?: boolean;
  closed?: boolean;
  trolleyStatus?: string;
  accessibilityProperties?: { numberWheelchairSpaces?: number };
  pictoProperties?: {
    wheelchairPicto?: boolean;
    bikePicto?: boolean;
    strollerPicto?: boolean;
    familyZonePicto?: boolean;
    businessZonePicto?: boolean;
  };
};
type FVehicle = {
  position?: number;
  number?: number | null;
  vehicleIdentifier?: { typeCodeName?: string; evn?: string };
  formationVehicleAtScheduledStops?: { stopPoint?: FStop; sectors?: string; track?: string }[];
  vehicleProperties?: FProps;
};
type FormationAnswer = {
  formationsAtScheduledStops?: { scheduledStop?: { stopPoint?: FStop }; formationShort?: { vehicleGoals?: FGoal[] } }[];
  formations?: { formationVehicles?: FVehicle[] }[];
};

const num = (v: unknown) =>
  ((n: number) => (Number.isFinite(n) ? n : 0))(
    typeof v === 'string' ? Number(v.trim()) : typeof v === 'number' ? v : NaN,
  );
const uint = (v: unknown) => Math.max(0, Math.floor(num(v))),
  txt = (v: unknown) => (typeof v === 'string' ? v : typeof v === 'number' ? String(v) : '');
const fromService = (json: FormationAnswer): Formation =>
  create(FormationSchema, {
    stops: (json.formationsAtScheduledStops || []).map((f) => ({
      uic: txt(f.scheduledStop?.stopPoint?.uic),
      goals: (f.formationShort?.vehicleGoals || []).map((g) => ({
        fromPosition: uint(g.fromVehicleAtPosition),
        toPosition: uint(g.toVehicleAtPosition),
        destination: txt(g.destinationStopPoint?.name),
      })),
    })),
    vehicles: (json.formations || [])
      .flatMap((f) => f.formationVehicles || [])
      .map((x) => {
        const p = x.vehicleProperties || {},
          pic = p.pictoProperties || {};
        return {
          position: uint(x.position),
          number: uint(x.number) || undefined,
          typeCode: txt(x.vehicleIdentifier?.typeCodeName),
          evn: txt(x.vehicleIdentifier?.evn),
          stops: (x.formationVehicleAtScheduledStops || []).map((a) => ({
            uic: txt(a.stopPoint?.uic),
            sectors: txt(a.sectors),
          })),
          fromUic: txt(p.fromStop?.uic),
          toUic: txt(p.toStop?.uic),
          lengthM: num(p.length),
          seatsFirst: uint(p.number1class),
          seatsSecond: uint(p.number2class),
          restaurantPlaces: uint(p.numberRestaurantSpace),
          beds: uint(p.numberBeds),
          bikePlatform: !!p.bikePlatform,
          bikeHooks: uint(p.numberBikeHooks),
          lowFloor: !!p.lowFloorTrolley,
          closed: !!p.closed,
          status: txt(p.trolleyStatus),
          wheelchairSpaces: uint(p.accessibilityProperties?.numberWheelchairSpaces),
          wheelchair: !!pic.wheelchairPicto,
          bike: !!pic.bikePicto,
          stroller: !!pic.strollerPicto,
          family: !!pic.familyZonePicto,
          business: !!pic.businessZonePicto,
        };
      }),
  });
const dist = (a: XY, b: XY) => Math.hypot(a[0] - b[0], a[1] - b[1]),
  models: Record<string, StationModel> = {};
const secsOf = (m: StationModel, ref: string) =>
  [...new Set(m.sectors!.filter((s) => s.ref === ref).map((s) => s.name))].sort();
const loadModel = (key: string) => (models[key] ??= loadStation(key + '.js'));
const mkCoach = (
  pos: number,
  sectors: string[],
  kind: TrainCoach['kind'] = 'coach',
  len = 26.8,
  id = 'c' + pos,
): TrainCoach => ({
  pos,
  number: pos,
  sectors,
  cls: kind === 'coach' ? 2 : null,
  kind,
  len,
  closed: false,
  declassed: false,
  wheelchair: false,
  bike: false,
  stroller: false,
  family: false,
  business: false,
  lowFloor: false,
  goesTo: null,
  reaches: null,
  id,
});
const UB = '8507000',
  UO = '8500218',
  UZ = '8503000',
  UBS = '8500010',
  UT = '8507100',
  US = '8507483';

group('Train formation parsing & coach selection');
test('sectorList, evuOf, parseFormation, parseTripFormation, shortKind & coachesFor', () => {
  for (const [s, want] of [
    ['A-D', ['A', 'B', 'C', 'D']],
    ['AB', ['A', 'B']],
    ['A,B', ['A', 'B']],
    ['c–e', ['C', 'D', 'E']],
    ['D-A', ['A', 'B', 'C', 'D']],
    ['BA', ['A', 'B']],
    ['N/A', []],
    ['', []],
  ] as [string, string[]][])
    eq(sectorList(s), want);
  for (const [op, want] of [
    ['Schweizerische Bundesbahnen SBB', 'SBBP'],
    ['SBB', 'SBBP'],
    ['BLS AG (bls)', 'BLSP'],
    ['Schweizerische Südostbahn (sob)', 'SOB'],
    ['THURBO', 'THURBO'],
    ['Rhätische Bahn', 'RhB'],
    ['Zentralbahn', 'ZB'],
    ['Oensingen-Balsthal-Bahn', 'OeBB'],
    ['Österreichische Bundesbahnen', null],
    ['ÖBB', null],
    ['Regionalverkehr Bern-Solothurn', null],
    ['', null],
  ] as [string, string | null][])
    eq(evuOf(op), want);

  const BERN = { uic: 8507000, name: 'Bern' },
    OLTEN = { uic: 8500218, name: 'Olten' },
    ZH = { uic: 8503000, name: 'Zürich HB' };
  const pf = (a: FormationAnswer, u: number | string, to?: number | string | null, arr?: boolean) =>
    parseFormation(fromService(a), u, to, arr);
  const fv = (
    position: number,
    stops: [FStop, string][],
    props: FProps = {},
    id: FVehicle['vehicleIdentifier'] = {},
    number?: number,
  ): FVehicle => ({
    position,
    ...(number != null ? { number } : {}),
    vehicleIdentifier: id,
    formationVehicleAtScheduledStops: stops.map(([stopPoint, sectors]) => ({ stopPoint, sectors })),
    vehicleProperties: props,
  });
  const veh = (p: number, s: string, props: FProps, typeCodeName = 'IC2000') =>
    fv(
      p,
      [
        [BERN, s],
        [OLTEN, 'N/A'],
      ],
      props,
      { typeCodeName, evn: 'x' + p },
      p,
    );
  const ANSWER: FormationAnswer = {
    formationsAtScheduledStops: [
      {
        scheduledStop: { stopPoint: BERN },
        formationShort: {
          vehicleGoals: [
            { fromVehicleAtPosition: 1, toVehicleAtPosition: 3, destinationStopPoint: OLTEN },
            {
              fromVehicleAtPosition: 4,
              toVehicleAtPosition: 6,
              destinationStopPoint: { uic: 8500010, name: 'Basel SBB' },
            },
          ],
        },
      },
    ],
    formations: [
      {
        formationVehicles: [
          veh(2, 'A,B', { number1class: 60, length: 26.8 }),
          veh(1, 'A', { length: 18.5 }, 'Re460'),
          veh(3, 'B', { number2class: 30, numberRestaurantSpace: 40 }),
          veh(4, 'C', { number2class: 110, pictoProperties: { wheelchairPicto: true } }),
          veh(5, 'C', { number2class: 110, closed: true }),
          veh(6, 'D', {
            number1class: 20,
            number2class: 80,
            trolleyStatus: 'Deklassiert',
            pictoProperties: { bikePicto: true },
          }),
        ],
      },
      { formationVehicles: [veh(4, 'C', { number2class: 110 }), fv(7, [[OLTEN, 'A']], {}, { evn: 'x7' })] },
    ],
  };
  const atV = (p: number, evn: string, s: string, from: number, to: number) =>
    fv(p, [[BERN, s]], { number2class: 100, fromStop: { uic: from }, toStop: { uic: to } }, { evn });
  const turn: FormationAnswer = {
    formations: [
      {
        formationVehicles: [
          atV(1, 'a', 'A', 8500218, 8507000),
          atV(2, 'b', 'B', 8500218, 8507000),
          atV(3, 'c', 'C', 8500218, 8507000),
        ],
      },
      { formationVehicles: [atV(1, 'b', 'B', 8507000, 8500010), atV(2, 'a', 'A', 8507000, 8500010)] },
    ],
  };
  const part = (p: number, typeCodeName: string, s: string, number2class: number) =>
    fv(p, [[BERN, s]], { number2class, fromStop: BERN, toStop: OLTEN }, { typeCodeName, evn: '94 85 7 526 803-2' });
  const unit = pf(
    {
      formationsAtScheduledStops: [BERN, OLTEN].map((stopPoint) => ({ scheduledStop: { stopPoint } })),
      formations: [
        {
          formationVehicles: [
            part(1, 'Bt526 AKL(F)', 'C', 56),
            part(2, 'Re526 AKL(.)', 'C', 0),
            part(3, 'B526 AKL(F)', 'B,C', 56),
            part(4, 'ABt526 AKL(F)', 'B', 34),
          ],
        },
      ],
    },
    8507000,
    8500218,
  )!;
  const legV = (p: number, evn: string, fromStop: FStop, toStop: FStop, stops: [FStop, string][]) =>
    fv(p, stops, { number2class: 80, fromStop, toStop }, { evn });
  const two: FormationAnswer = {
    formationsAtScheduledStops: [BERN, OLTEN, ZH].map((stopPoint) => ({ scheduledStop: { stopPoint } })),
    formations: [
      {
        formationVehicles: [
          legV(1, 'a', BERN, OLTEN, [
            [BERN, 'A'],
            [OLTEN, 'A'],
            [ZH, 'A'],
          ]),
          legV(2, 'b', BERN, OLTEN, [
            [BERN, 'B'],
            [OLTEN, 'B'],
            [ZH, 'B'],
          ]),
        ],
      },
      {
        formationVehicles: [
          legV(1, 'c', OLTEN, ZH, [
            [BERN, 'A'],
            [OLTEN, 'A'],
            [ZH, 'C'],
          ]),
          legV(2, 'd', OLTEN, ZH, [
            [BERN, 'B'],
            [OLTEN, 'B'],
            [ZH, 'D'],
          ]),
          legV(3, 'a', OLTEN, ZH, [
            [OLTEN, 'C'],
            [ZH, 'E'],
          ]),
          legV(4, 'b', OLTEN, ZH, [
            [OLTEN, 'D'],
            [ZH, 'F'],
          ]),
        ],
      },
    ],
  };
  const cs = pf(ANSWER, UB)!,
    tc = (
      position: number,
      sector: string,
      number: string | null,
      type: string,
      classes: number[],
      offers: string[] = [],
    ) => ({ position, sector, number, type, classes, offers, closed: false });
  const TRIP: TripFormationStop[] = [
    {
      station: { id: '8507493' },
      destinations: [{ id: UBS, name: 'Basel SBB', fromPosition: 1, toPosition: 4 }],
      coaches: [
        tc(1, 'A', null, 'locomotive', []),
        tc(2, 'B', '1', 'coach', [1], ['wheelchair', 'business']),
        tc(3, 'C', '2', 'coach', [2]),
        tc(4, 'D', '3', 'family', [2]),
      ],
    },
    {
      station: { id: UB },
      coaches: [
        tc(1, 'A', '3', 'family', [2]),
        tc(2, 'B', '2', 'coach', [2]),
        tc(3, 'C', '1', 'coach', [1], ['wheelchair']),
        tc(4, 'D', null, 'locomotive', []),
        tc(5, 'E', '9', 'parked', []),
      ],
      destinations: [
        { id: UBS, name: 'Basel SBB', fromPosition: 1, toPosition: 3 },
        { id: '8501609', name: 'Brig', fromPosition: 4, toPosition: 5 },
      ],
    },
    {
      station: { id: UBS },
      coaches: [tc(1, 'D', '3', 'family', [2]), tc(2, 'C', '2', 'coach', [2]), tc(3, 'B', '1', 'coach', [1])],
    },
  ];
  const tf1 = parseTripFormation(TRIP, '8507493', UBS)!,
    tfB = parseTripFormation(TRIP, 8507000, UBS)!;
  const sv = (
    position: number,
    shortKind: string,
    fromUic: string,
    toUic: string,
    stops: [string, string][],
    extra: Record<string, unknown> = {},
  ) => ({ position, shortKind, fromUic, toUic, stops: stops.map(([uic, sectors]) => ({ uic, sectors })), ...extra });
  const SHORT = create(FormationSchema, {
    stops: [
      {
        uic: UB,
        goals: [
          { fromPosition: 1, toPosition: 2, destination: 'Spiez' },
          { fromPosition: 3, toPosition: 4, destination: 'Interlaken Ost' },
        ],
      },
      {
        uic: UT,
        goals: [
          { fromPosition: 3, toPosition: 4, destination: 'Interlaken Ost' },
          { fromPosition: 1, toPosition: 2, destination: 'Spiez' },
        ],
      },
      { uic: US },
      { uic: '8507492' },
    ],
    vehicles: [
      sv(1, 'LK', UB, US, [
        [UB, 'A'],
        [UT, 'E'],
      ]),
      sv(
        2,
        '1',
        UB,
        US,
        [
          [UB, 'A'],
          [UT, 'E'],
        ],
        { number: 11 },
      ),
      sv(
        3,
        '2',
        UB,
        US,
        [
          [UB, 'B'],
          [UT, 'D'],
        ],
        { number: 12, wheelchair: true, lowFloor: true },
      ),
      sv(
        4,
        '2',
        UB,
        US,
        [
          [UB, 'B'],
          [UT, 'D'],
        ],
        { number: 13 },
      ),
      sv(1, '2', US, '8507492', [[US, 'A']], { number: 13 }),
      sv(2, '2', US, '8507492', [[US, 'A']], { number: 12, closed: true, wheelchair: true, lowFloor: true }),
    ],
  });
  const sb = parseFormation(SHORT, UB, UT)!,
    SPLIT: FormationAnswer = JSON.parse(JSON.stringify(ANSWER));
  const allKinds = ['12', 'FA', 'K', 'CC', 'WL', 'WR', 'W1', 'W2', 'D', '?'].map((shortKind, i) => ({
    position: i + 1,
    shortKind,
    stops: [{ uic: '1', sectors: 'A' }],
  }));
  for (const v of SPLIT.formations![0].formationVehicles!)
    if ((v.position || 0) >= 4)
      v.formationVehicleAtScheduledStops!.push({ stopPoint: { uic: 8500010, name: 'Basel SBB' }, sectors: 'N/A' });
  const pos = (arr: TrainCoach[], r: { picks: number[] }) => r.picks.map((i) => arr[i].pos),
    plainCs = pf(ANSWER, 8507000)!.map((c) => ({ ...c, goesTo: null }));
  const toBasel = pf(SPLIT, 8507000, 8500010)!,
    toOlten = pf(SPLIT, 8507000, 8500218)!,
    unk = pf(SPLIT, 8507000, 8503000)!;
  eq(
    [
      cs.map((c) => c.pos),
      cs.map((c) => c.kind),
      cs.map((c) => c.cls),
      cs.map((c) => c.goesTo),
      pf(ANSWER, UZ),
      parseFormation(null, UB),
      pf({}, UB),
      pf(turn, 8507000)!.map((c) => c.pos + c.sectors.join('')),
      pf(turn, 8507000, null, true)!.map((c) => c.pos + c.sectors.join('')),
      unit.map((c) => `${c.pos}${c.kind[0]}${c.sectors.join('')}`),
      new Set(unit.map((c) => c.id)).size,
      pf(two, 8507000)!.map((c) => c.id + c.sectors.join('')),
      pf(two, 8503000, null, true)!.map((c) => c.id + c.sectors.join('')),
      pf(two, 8507000, 8503000)!.map((c) => c.reaches),
      tf1.map((c) => `${c.pos}${c.sectors.join('')}${c.cls ?? '-'}${c.kind[0]}`),
      tf1.map((c) => c.reaches),
      tf1.map((c) => c.id),
      tfB.map((c) => c.id),
      tfB.map((c) => c.reaches),
      tfB.map((c) => c.goesTo),
      coachesFor(tfB, 1, false),
      parseTripFormation(TRIP, 8507000, 8501609)!.map((c) => c.reaches),
      parseTripFormation(TRIP, UB, '8509000')!.map((c) => c.reaches),
      parseTripFormation(TRIP, UZ),
      parseTripFormation(null, UB),
      sb.map((c) => `${c.pos}${c.sectors.join('')}${c.cls ?? '-'}${c.kind[0]}`),
      sb.map((c) => c.id),
      sb.map((c) => c.goesTo),
      coachesFor(sb, 1, false),
      parseFormation(SHORT, UT)!.map((c) => `${c.id}${c.sectors.join('')}`),
      parseFormation(SHORT, US)!.map((c) => `${c.id}${c.closed ? '-' : ''}`),
      parseFormation(create(FormationSchema, { vehicles: allKinds }), '1')!.map((c) => `${c.kind}:${c.cls ?? '-'}`),
      pos(plainCs, coachesFor(plainCs, 1, false)),
      pos(plainCs, coachesFor(plainCs, 2, false)),
      pos(plainCs, coachesFor(plainCs, 2, true)),
      coachesFor(
        plainCs.filter((c) => c.cls === 2 && c.kind === 'coach'),
        1,
        false,
      ),
      coachesFor(plainCs, 1, true),
      toBasel.map((c) => c.reaches),
      pos(toBasel, coachesFor(toBasel, 2, false)),
      pos(toBasel, coachesFor(toBasel, 1, false)),
      pos(toOlten, coachesFor(toOlten, 1, false)),
      coachesFor(unk, 2, false),
    ],
    [
      [1, 2, 3, 4, 5, 6],
      ['loco', 'coach', 'restaurant', 'coach', 'coach', 'coach'],
      [null, 1, 2, 2, 2, 12],
      ['Olten', 'Olten', 'Olten', 'Basel SBB', 'Basel SBB', 'Basel SBB'],
      null,
      null,
      null,
      ['1B', '2A'],
      ['1A', '2B', '3C'],
      ['1cC', '2lC', '3cBC', '4cB'],
      4,
      ['aA', 'bB'],
      ['cC', 'dD', 'aE', 'bF'],
      [null, null],
      ['1A-l', '2B1c', '3C2c', '4D2c'],
      [true, true, true, true],
      ['pos:1@8507493', 'no:1', 'no:2', 'no:3'],
      ['no:3', 'no:2', 'no:1', 'pos:4@8507000', 'no:9'],
      [true, true, true, null, false],
      ['Basel SBB', 'Basel SBB', 'Basel SBB', 'Brig', 'Brig'],
      { picks: [2], missing: null },
      [null, null, null, true, true],
      [null, null, null, null, null],
      null,
      null,
      ['1A-l', '2A1c', '3B2c', '4B2c'],
      ['pos:1', 'no:11', 'no:12', 'no:13'],
      ['Spiez', 'Spiez', 'Interlaken Ost', 'Interlaken Ost'],
      { picks: [1], missing: null },
      ['pos:1E', 'no:11E', 'no:12D', 'no:13D'],
      ['no:13', 'no:12-'],
      [
        'coach:12',
        'coach:2',
        'other:-',
        'sleeper:2',
        'sleeper:-',
        'restaurant:-',
        'restaurant:1',
        'restaurant:2',
        'luggage:-',
        'other:-',
      ],
      [2, 6],
      [4, 6],
      [4],
      { picks: [], missing: 'class' },
      { picks: [], missing: 'wheelchair' },
      [false, false, false, true, true, true],
      [4, 6],
      [6],
      [2, 6],
      { picks: [], missing: 'portion' },
    ],
  );
  assert(
    cs[1].sectors.join() === 'A,B' &&
      cs[0].len === 18.5 &&
      cs[4].closed &&
      !cs[3].closed &&
      cs[5].declassed &&
      cs[5].bike &&
      cs[3].wheelchair &&
      tf1[1].wheelchair &&
      tf1[1].business &&
      tf1[3].family &&
      tf1[0].len === 18.5 &&
      tf1[1].len === 26.5 &&
      tfB[4].closed &&
      tfB[4].kind === 'other' &&
      sb[2].wheelchair &&
      sb[2].lowFloor &&
      sb[1].len === 26.5 &&
      sb[0].len === 18.5 &&
      unk.every((c) => c.reaches === null),
    'formation props',
  );
});

await testAsync('missing coaches and forecasts never trigger a request to a second service', async () => {
  const asked: string[] = [];
  const fakeFetch = async (url: string) => {
    asked.push(url);
    throw Error('Unexpected request');
  };
  await withGlobals({ fetch: fakeFetch }, async () => {
    const end = (uic: string): RideEnd => ({
      uic,
      ref: '7',
      sectors: 'A-D',
      name: 'Bern',
      key: null,
      walk: null,
      ll: null,
      heading: null,
    });
    const tr = (n: string, occupancy?: Station3DTrain['occupancy']): Station3DTrain => ({
      id: 'trip-' + n,
      publicTrip: true,
      mode: 'train',
      role: 'board',
      board: end(UB),
      alight: end(UZ),
      through: true,
      number: n,
      operator: 'Unknown Railway',
      category: 'IC',
      line: 'IC8',
      headsign: 'Zürich HB',
      date: '2026-12-10',
      dep: 1_797_000_000,
      uic: UB,
      ref: '7',
      sectors: 'A-D',
      ...(occupancy !== undefined ? { occupancy } : {}),
    });
    const eng: TrainEngine = {
      base: '',
      formation: () => Promise.reject(new Error('none')),
    };
    const calls: string[] = [],
      remote = {
        base: 'https://engine.test',
        formation: async () => {
          calls.push('formation');
          return create(FormationSchema);
        },
      },
      train = { ...tr('1083'), operator: 'SBB', trip: 'test-trip', publicTrip: false },
      local = await loadTrain(train, remote, true),
      occupancy = { first: 2, second: null } as const;
    eq([local.crowd, local.coaches, !!local.retry], [null, null, false]);
    eq((await loadTrain({ ...train, occupancy }, remote)).crowd, occupancy);
    eq((await formationFor(train, remote)).formation, null);
    eq([calls, asked], [[], []]);
    eq((await loadTrain(tr('20900', null), eng)).crowd, null);
    eq((await loadTrain(tr('20900', occupancy), eng)).crowd, occupancy);
    const missing = await loadTrain({ ...train, publicTrip: true }, remote);
    eq([missing.crowd, missing.coaches, missing.missing], [null, null, 'none']);
    const failed = await loadTrain(
      { ...train, publicTrip: true },
      {
        base: remote.base,
        formation: async () => {
          throw Error('offline');
        },
      },
      true,
    );
    eq([failed.crowd, failed.coaches, failed.missing, failed.retry], [null, null, 'failed', true]);
    eq(calls, ['formation']);
    eq(asked, []);
  });
});

group('Train/tram/bus layout & door-to-door coach planning');
await testAsync('the train you get off stands in its published order, or as a typical one', async () => {
  // It turns at Bern: 11, 12 and 13 come in from C to A, and it leaves as 13 and 12.
  const coach = (position: number, number: number, sectors: string, fromUic: string, toUic: string) => ({
    ...{ position, number, evn: 'e' + number, lengthM: 26.4, fromUic, toUic, stops: [{ uic: UB, sectors }] },
    ...(number === 11 ? { seatsFirst: 60 } : { seatsSecond: 90 }),
  });
  const turning = create(FormationSchema, {
    vehicles: [
      coach(1, 11, 'C', UZ, UB),
      coach(2, 12, 'B', UZ, UB),
      coach(3, 13, 'A', UZ, UB),
      coach(1, 13, 'C', UB, UBS),
      coach(2, 12, 'B', UB, UBS),
    ],
  });
  let calls = 0;
  const load = (number: string, formation: Formation | null, publicTrip = true) => {
    const end = { uic: UB, ref: '7', sectors: 'A-C' } as RideEnd;
    const train = { id: number, trip: number, number, publicTrip, role: 'alight', mode: 'train', through: true };
    const at = {
      operator: 'SBB',
      category: 'IC',
      line: 'IC1',
      headsign: 'Bern',
      date: '2026-12-10',
      dep: 0,
      board: { ...end, uic: UZ },
      alight: end,
      ...end,
    };
    return loadTrain({ ...train, ...at } as Station3DTrain, {
      base: 'https://engine.test',
      formation: async () => (calls++, formation ?? Promise.reject(new Error('offline'))),
    });
  };
  // from sector A on
  const drawn = ({ coaches, sectors }: { coaches: TrainCoach[] | null; sectors: string[] }) => {
    const { cars, sectors: along } = layoutTrain(loadModel('bern'), '7', { coaches, sectors, approx: true })!;
    const at = (name: string) => along.find((s) => s.name === name)!.s0;
    return (at('A') < at('C') ? cars : cars.toReversed()).map((c) => c.coach?.number ?? null);
  };
  const shown = await load('9101', turning);
  eq(drawn(shown), [13, 12, 11]);
  eq(
    shown.coaches!.map((c) => c.cls),
    [1, 2, 2],
  );
  eq(
    parseFormation(turning, UB, UBS)!.map((c) => c.number),
    [13, 12],
  );
  eq(calls, 1);
  for (const typical of [
    await load('9102', create(FormationSchema)),
    await load('9103', null),
    await load('9101', turning, false),
  ]) {
    eq(typical.coaches, null);
    const cars = drawn(typical);
    assert(cars.length >= 2 && cars.every((c) => c === null));
  }
  eq(calls, 3);
});
test('only trains on metre gauge are narrow, at real stations with both', () => {
  for (const [key, narrow, wide] of [
    ['chur', '10', '8'],
    ['bern', '21', '7'],
  ] as const) {
    const of = (ref: string) => layoutTrain(loadModel(key), ref, { coaches: null, sectors: [], approx: true })?.narrow;
    eq([of(narrow), of(wide)], [true, false]);
  }
});
test('layoutTrain across 7 real stations, layoutAtStop tram/bus & pickCoach', () => {
  for (const [key, ref] of [
    ['bern', '7'],
    ['zurich', '3'],
    ['basel', '1'],
    ['wankdorf', '1'],
  ] as const) {
    const model = loadModel(key),
      names = secsOf(model, ref);
    const cs = [
      mkCoach(1, [names[0]], 'loco', 18.5),
      mkCoach(2, [names[0]]),
      mkCoach(3, [names[1]]),
      mkCoach(4, [names[1]]),
      mkCoach(5, [names[2]]),
      mkCoach(6, [names[2]]),
    ];
    const L = layoutTrain(model, ref, { coaches: cs, sectors: [] })!,
      Lf = layoutTrain(model, ref, { coaches: null, sectors: names.slice(0, 2) })!;
    const ord = JSON.stringify(L.cars.map((c) => c.coach!.pos)),
      sm = L.sectors[0],
      loco = L.cars.find((c) => c.coach!.kind === 'loco')!;
    const sa = Lf.sectors.find((s) => s.name === names[0])!,
      sb = Lf.sectors.find((s) => s.name === names[1])!;
    const lo = Math.min(sa.s0, sa.s1, sb.s0, sb.s1),
      hi = Math.max(sa.s0, sa.s1, sb.s0, sb.s1);
    assert(
      L &&
        !L.guessed &&
        L.cars.length === cs.length &&
        L.cars.every((c, i) => !i || Math.abs(L.cars[i - 1].s1 - c.s0) < 0.01) &&
        L.cars.every((c) => {
          const sec = L.sectors.find((s) => s.name === c.coach!.sectors[0])!,
            mid = (c.s0 + c.s1) / 2;
          const sLo = Math.min(sec.s0, sec.s1),
            sHi = Math.max(sec.s0, sec.s1),
            slack = (sHi - sLo) / 2 + 15;
          return Math.abs(c.s1 - c.s0 - c.coach!.len) < 0.01 && mid > sLo - slack && mid < sHi + slack;
        }) &&
        (ord === '[1,2,3,4,5,6]' || ord === '[6,5,4,3,2,1]') &&
        dist(sm.a, sm.mid) + dist(sm.mid, sm.b) < Math.abs(sm.s1 - sm.s0) + 3 &&
        Math.abs(Math.hypot(L.side[0], L.side[1]) - 1) < 1e-6 &&
        loco.noseA &&
        loco.noseB &&
        [L.cars[0], L.cars.at(-1)!].filter((c) => c !== loco).every((c) => c.noseA || c.noseB) &&
        Lf.cars.length >= 2 &&
        Math.abs(Lf.cars[0].s0 - lo) < 0.01 &&
        Math.abs(Lf.cars.at(-1)!.s1 - hi) < 0.01 &&
        Lf.cars.every((c, i) => c.coach === null && c.idx === 1000 + i),
      `${key} ${ref}`,
    );
  }
  for (const key of ['zurich', 'basel', 'luzern', 'lausanne', 'geneve', 'bern', 'wankdorf']) {
    const model = loadModel(key);
    for (const ref of [...new Set(model.sectors!.map((s) => s.ref))]) {
      const names = secsOf(model, ref);
      const cs = Array.from({ length: 12 }, (_, i) =>
        mkCoach(i + 1, [names[Math.min(names.length - 1, Math.floor((i * names.length) / 12))]]),
      );
      const L = layoutTrain(model, ref, { coaches: cs, sectors: [] });
      if (L)
        assert(
          Math.abs(Math.min(...L.sectors.map((s) => Math.min(s.s0, s.s1)))) < 0.01 &&
            L.cars.every((c) => Math.abs(dist(c.a, c.b) - 26.8) < 3),
          `${key} ${ref}`,
        );
    }
  }
  eq(layoutTrain(loadModel('bern'), '999', { coaches: null, sectors: ['A'] }), null);
  for (const [list, want] of [
    [
      [
        { id: 'a', inS: 100, outS: 50 },
        { id: 'b', inS: 60, outS: 60 },
        { id: 'c', inS: 30, outS: 200 },
      ],
      'b',
    ],
    [
      [
        { id: 'a', inS: 100, outS: null },
        { id: 'b', inS: 60, outS: null },
      ],
      'b',
    ],
    [
      [
        { id: 'a', inS: 10, outS: Infinity },
        { id: 'b', inS: 60, outS: 60 },
      ],
      'b',
    ],
    [[{ id: 'a', inS: Infinity, outS: 1 }], null],
    [
      [
        { id: 'a', inS: 50, outS: 50 },
        { id: 'b', inS: 40, outS: 60 },
      ],
      'b',
    ],
  ] as const)
    eq(pickCoach([...list]), want);
  const bern = loadModel('bern'),
    zurich = loadModel('zurich'),
    Lb = layoutTrain(bern, '7', { coaches: null, sectors: ['C', 'D', 'E'] })!;
  const st7 = bern.stops!.find((s) => s.mode === 'train' && s.ref === '7')!,
    ent = { entrance: 'Bahnhofplatz (main hall)' };
  for (const c of Lb.cars) {
    const xy: XY = [0, 1].map((i) => (c.a[i] + c.b[i]) / 2 + Lb.side[i] * 2.6) as unknown as XY;
    const r = SR.route(bern, ent, { stop: { uic: st7.uic, ref: '7', at: xy } }, {})!;
    assert(r.toAt && dist(r.points.at(-1)! as unknown as XY, xy) < 9, 'door routed');
  }
  const fb = SR.route(bern, ent, { stop: { uic: st7.uic, ref: '7', at: [0, 0], sector: 'D' } }, {})!;
  const tramStop = zurich.stops!.find((s) => s.mode === 'tram')!,
    busStop = bern.stops!.find((s) => s.mode === 'bus' && s.ref === 'U')!;
  const Lt = layoutAtStop(zurich, 'tram', {
    uic: tramStop.uic,
    ref: tramStop.ref || '',
    ll: SR.toLngLat(zurich, tramStop.xy),
    heading: 90,
  })!;
  const front = Lt.cars.at(-1)!.b,
    d: XY = [-Lt.side[1], Lt.side[0]],
    Lbus = layoutAtStop(bern, 'bus', { uic: busStop.uic, ref: 'U', ll: null, heading: 0 })!;
  const ahead = Math.max(
    0,
    ...(tramStop.nodes || []).map((n) =>
      ((p) => (p[0] - tramStop.xy[0]) * d[0] + (p[1] - tramStop.xy[1]) * d[1])(zurich.graph.nodes[n]),
    ),
  );
  const along = (front[0] - tramStop.xy[0]) * d[0] + (front[1] - tramStop.xy[1]) * d[1];
  assert(
    !fb.toAt &&
      fb.toSectors?.[0] === 'D' &&
      Lt.kind === 'tram' &&
      Lt.cars.length === 4 &&
      Math.abs(along - (ahead >= 10 ? ahead : 0)) < 8 &&
      d[0] * Math.sin(Math.PI / 2) + d[1] * Math.cos(Math.PI / 2) >= 0 &&
      Math.abs(Lt.cars[3].s1 - Lt.cars[0].s0 - 36) < 0.01 &&
      Lbus.cars.length === 2 &&
      Math.abs(dist(Lbus.cars[1].b, busStop.xy) - 1.7) < 0.01 &&
      layoutAtStop(bern, 'bus', { uic: busStop.uic, ref: 'U', ll: null, heading: null }) === null,
  );
});

await testAsync(
  'planCoach single ride, optimality, wheelchair, chained transfers, retries & planNearestDoor',
  async () => {
    const BERN = 8507000,
      ZH = 8503000,
      BH = 'Bahnhofplatz (main hall)',
      BP = 'Bahnhofplatz';
    const bern = loadModel('bern'),
      zurich = loadModel('zurich'),
      basel = loadModel('basel');
    const sB = secsOf(bern, '7'),
      sZ = secsOf(zurich, '7'),
      sB8 = secsOf(bern, '8'),
      sBs1 = secsOf(basel, '1');
    const mkAns = (n: number, stops: [number, string[]][], prefix: string, cls1 = 0): FormationAnswer => ({
      formations: [
        {
          formationVehicles: Array.from(
            { length: n },
            (_, i): FVehicle => ({
              position: i + 1,
              number: i === 0 ? 0 : i + 1,
              vehicleIdentifier: { evn: prefix + i, typeCodeName: i === 0 ? 'Re460' : 'IC2000' },
              formationVehicleAtScheduledStops: stops.map(([uic, s], k) => ({
                stopPoint: { uic },
                sectors: s[Math.min(s.length - 1, Math.floor(((k ? n - 1 - i : i) * s.length) / n))],
              })),
              vehicleProperties:
                i === 0
                  ? { length: 18.5 }
                  : { length: 26.8, number1class: i < cls1 ? 60 : 0, number2class: i >= cls1 ? 110 : 0 },
            }),
          ),
        },
      ],
    });
    const ANSWER = mkAns(
        10,
        [
          [BERN, sB],
          [ZH, sZ],
        ],
        'v',
        3,
      ),
      engine: TrainEngine = { base: 'data:', formation: async () => fromService(ANSWER) };
    const mkEnd = (uic: number | string, ref: string, name: string, key: string, walk: RideEnd['walk']): RideEnd => ({
      uic: String(uic),
      ref,
      sectors: '',
      name,
      key,
      walk,
      ll: null,
      heading: null,
    });
    const ride = (role: 'board' | 'alight', fromEnt: string, toEnt: string, id = 'ride1'): Station3DTrain => ({
      id,
      publicTrip: true,
      mode: 'train',
      role,
      through: true,
      number: '1083',
      operator: 'SBB',
      category: 'IC',
      line: 'IC1',
      headsign: 'Zürich HB',
      date: '2026-11-24',
      dep: null,
      uic: role === 'board' ? UB : UZ,
      ref: '7',
      sectors: '',
      toUic: UZ,
      toName: 'Zürich HB',
      board: mkEnd(UB, '7', 'Bern', 'bern', { entrance: fromEnt }),
      alight: mkEnd(UZ, '7', 'Zürich HB', 'zurich', { entrance: toEnt }),
    });
    const ctx = { engine, loadModel: async (k: string) => loadModel(k), router: () => SR, cls: 2 as const, prefs: {} };
    const split = { ...ride('board', BH, BP, 'split'), section: 'Domodossola (I)', through: false };
    const divided = [
      { fromPosition: 1, toPosition: 2, destination: 'Zweisimmen' },
      { fromPosition: 3, toPosition: 4, destination: 'Domodossola' },
    ];
    const boarding = (goals: typeof divided) =>
      coachesAt(
        {
          formation: create(FormationSchema, {
            stops: [{ uic: UB, goals }],
            vehicles: ['A', 'B', 'B', 'C'].map((sectors, i) => ({
              position: i + 1,
              seatsSecond: 1,
              stops: [{ uic: UB, sectors }],
            })),
          }),
        },
        split,
      ).coaches!;
    const verified = boarding(divided),
      unknown = boarding([]);
    eq(coachesFor(verified, 2, false).picks, [2, 3]);
    eq(sectionSectors(verified), ['C'], 'omit sectors shared by both sections');
    eq(coachesFor(unknown, 2, false).missing, 'portion');
    eq(sectionSectors(unknown), []);
    eq(await planNearestDoor(split, ctx, sB, null), null, 'no guessed door on a split train');
    eq((await planCoach(split, ctx))?.missing, 'portion', 'no section labels in full formation');
    const pb = (await planCoach(ride('board', BH, BP), ctx))!,
      pa = (await planCoach(ride('alight', BH, BP), ctx))!;
    assert(
      pb.coachId &&
        pb.coachId === pa.coachId &&
        /^v[3-9]$/.test(pb.coachId) &&
        pb.board!.seconds! > 0 &&
        pb.alight!.seconds! > 0 &&
        pb.board!.door &&
        pb.alight!.door,
      'same coach both ends',
    );
    eq(pb.weighed, ['in', 'out']);
    const best = pb.board!.seconds! + pb.alight!.seconds!,
      closed = new Set([pb.coachId!]);
    for (let round = 0; round < 4; round++) {
      const ans: FormationAnswer = JSON.parse(JSON.stringify(ANSWER));
      for (const v of ans.formations![0].formationVehicles!)
        if (closed.has(v.vehicleIdentifier!.evn!)) v.vehicleProperties!.closed = true;
      const other = (await planCoach(
        { ...ride('board', BH, BP, 'closed-' + round), number: String(2000 + round) },
        { ...ctx, engine: { base: 'data:', formation: async () => fromService(ans) } },
      ))!;
      assert(
        other.coachId && !closed.has(other.coachId) && other.board!.seconds! + other.alight!.seconds! >= best - 1,
        'optimal coach',
      );
      closed.add(other.coachId!);
    }
    const pw = (await planCoach(ride('board', BH, BP, 'r-w'), { ...ctx, prefs: { wheelchair: true } }))!;
    const coaches = ANSWER.formations![0].formationVehicles!.map((v, i) =>
      mkCoach(
        i + 1,
        [v.formationVehicleAtScheduledStops![0].sectors!],
        i === 0 ? 'loco' : 'coach',
        i === 0 ? 18.5 : 26.8,
        'v' + i,
      ),
    );
    const L7 = layoutTrain(bern, '7', { coaches, sectors: [] })!,
      d4 = doorsOf(L7, 4);
    eq([pw.coachId, pw.missing, doorsOf(L7, 0).length, d4.length], [null, 'wheelchair', 0, 2]);
    assert(
      !!(await planCoach(ride('board', BH, 'Eingang Löwenplatz', 'r-b'), ctx))?.coachId &&
        d4.every(
          (x) =>
            Math.abs(dist(x.xy, x.inside) - 2.6) < 0.01 &&
            (x.xy[0] - x.inside[0]) * L7.side[0] + (x.xy[1] - x.inside[1]) * L7.side[1] > 0,
        ),
    );

    const A1 = mkAns(
        8,
        [
          [ZH, sZ],
          [BERN, sB],
        ],
        `w${ZH}`,
      ),
      A2 = mkAns(
        8,
        [
          [BERN, sB8],
          [8500010, sBs1],
        ],
        `w${BERN}`,
      );
    const c2 = {
      ...ctx,
      engine: {
        base: 'data:',
        formation: async (_e: string, _d: string, t: string) => fromService(t === '4001' ? A2 : A1),
      } as TrainEngine,
    };
    const r1 = (): Station3DTrain => ({
      ...ride('board', BP, BP, 'zb'),
      number: '3001',
      uic: UZ,
      toUic: UB,
      headsign: 'Bern',
      toName: 'Bern',
      board: mkEnd(UZ, '7', 'Zürich HB', 'zurich', { entrance: BP }),
      alight: mkEnd(UB, '7', 'Bern', 'bern', { stop: { uic: UB, ref: '8' } }),
    });
    const r2 = (): Station3DTrain => ({
      ...ride('board', BP, BP, 'bb'),
      number: '4001',
      line: 'IC6',
      uic: UB,
      ref: '8',
      toUic: UBS,
      headsign: 'Basel SBB',
      toName: 'Basel SBB',
      board: mkEnd(UB, '8', 'Bern', 'bern', { stop: { uic: UB, ref: '7' } }),
      alight: mkEnd(UBS, '1', 'Basel SBB', 'basel', { entrance: basel.entrances![0].name }),
    });
    const mkCh = (tag: string, o1: Partial<Station3DTrain> = {}, o2: Partial<Station3DTrain> = {}) => {
      const a = { ...r1(), ...(tag ? { id: 'zb-' + tag } : {}), ...o1 },
        b = { ...r2(), ...(tag ? { id: 'bb-' + tag } : {}), ...o2 },
        chain = [a, b];
      return [{ ...a, chain }, { ...b, chain }, chain] as const;
    };
    const [ch0, ch1] = mkCh('');
    const [p1, p2, p1a, s1, s2] = (
      await Promise.all([
        planCoach(ch0, c2),
        planCoach(ch1, c2),
        planCoach({ ...ch0, role: 'alight' }, c2),
        planCoach({ ...r1(), id: 'zb-solo' }, c2),
        planCoach({ ...r2(), id: 'bb-solo' }, c2),
      ])
    ).map((x) => x!);
    const soloChange = SR.route(
      bern,
      { stop: { uic: UB, ref: '7', at: s1.alight!.door!.xy, sector: s1.alight!.door!.sector } },
      { stop: { uic: UB, ref: '8', at: s2.board!.door!.xy, sector: s2.board!.door!.sector } },
      {},
    )!;
    const fast = p1.alight!.seconds!,
      stairs = Object.create(SR) as typeof SR;
    // (as if the fastest walks of the change broke a preference)
    stairs.doors = (m, a, b, pr) => {
      const r = SR.doors(m, a, b, pr),
        change = a?.stop?.ref === '7' && b?.stop?.ref === '8';
      const late = (w: StationDoorWalk | null) => w && { ...w, rank: w.rank + (w.seconds <= fast + 0.5 ? 100000 : 0) };
      return change ? { ...r, walks: r.walks.map((row) => row.map(late)) } : r;
    };
    const [chS0, chS1] = mkCh('s'),
      [chO0] = mkCh('o', { number: '3005' }, { operator: 'Nowhere Rail' });
    const [q1, q2] = await Promise.all([
      planCoach(chS0, { ...c2, router: () => stairs }),
      planCoach(chS1, { ...c2, router: () => stairs }),
    ]);
    const firstP = planCoach(chO0, c2);
    assert(
      p1.coachId &&
        p2.coachId &&
        p1a.coachId === p1.coachId &&
        p1.alight!.seconds != null &&
        p1.alight!.seconds === p2.board!.seconds &&
        p1.board!.seconds! + p1.alight!.seconds! + p2.alight!.seconds! <=
          s1.board!.seconds! + soloChange.seconds + s2.alight!.seconds! + 1 &&
        q1!.alight!.seconds === q2!.board!.seconds &&
        q1!.alight!.seconds! > fast + 0.5 &&
        q1!.alight!.seconds! < 3600 &&
        !!(await firstP)?.coachId &&
        planCoach(chO0, c2) === firstP,
      'chained transfers',
    );

    let fail = true,
      asked = 0,
      downAsked = 0;
    const flaky: TrainEngine = {
      base: 'data:',
      formation: async (_e, _d, t) => {
        if (t === '4003') asked++;
        if (fail && t === '4003') throw new Error('network');
        return fromService(t === '4003' ? A2 : A1);
      },
    };
    const c3 = { ...ctx, engine: flaky },
      [chF0, chF1, chF] = mkCh('f', { number: '3003' }, { number: '4003' });
    const nearest = () =>
      planNearestDoor({ ...chF1, board: { ...chF1.board, via: { ...chF[0], role: 'alight' } } }, c3, [], null);
    mock.timers.enable({ apis: ['setTimeout'] });
    try {
      const [a1, a2] = [await planCoach(chF0, c3), await planCoach(chF1, c3)];
      mock.timers.tick(100);
      await nearest();
      const bounded = a1?.coachId && !a2 && asked <= 2;
      mock.timers.tick(3100);
      await nearest();
      fail = false;
      mock.timers.tick(3100);
      const [b1, b2] = [(await planCoach({ ...chF0, role: 'alight' }, c3))!, (await planCoach(chF1, c3))!];
      const down: TrainEngine = {
        base: 'data:',
        formation: async () => (downAsked++, Promise.reject(new Error('network'))),
      };
      const [, chN1] = mkCh('n', { number: '3007' }, { operator: 'Nowhere Rail' });
      for (let i = 0; i < 3; i++) {
        await planCoach(chN1, { ...ctx, engine: down });
        mock.timers.tick(3100);
      }
      assert(
        bounded && b1.alight!.seconds != null && b1.alight!.seconds === b2.board!.seconds && downAsked === 1,
        'retries & recovery',
      );
    } finally {
      mock.timers.reset();
    }
    const NOKEY: TrainEngine = {
      base: 'data:',
      formation: async () =>
        Promise.reject(Object.assign(new Error('no key'), { reason: 'refused', code: Code.FailedPrecondition })),
    };
    const Lf = layoutTrain(bern, '7', { coaches: null, sectors: sB.slice(0, 2) })!,
      fd = doorsOf(Lf, Lf.cars[1].idx);
    const base = ride('board', BH, BP, 'r-near'),
      secs = ['A', 'B', 'C', 'D'].filter((s) => sB.includes(s));
    const tNear: Station3DTrain = { ...base, sectors: 'A-D', board: { ...base.board, sectors: 'A-D' } };
    const pn = (await planNearestDoor(tNear, { ...ctx, engine: NOKEY }, secs, null))!,
      laySecs = layoutTrain(bern, '7', { coaches: null, sectors: secs })!;
    const arrPt = SR.route(bern, { entrance: BH }, { stop: { uic: UB, ref: '7' } }, {})!.points.at(-1)!;
    const qa = (await planNearestDoor(
      { ...tNear, id: 'r-near2' },
      { ...ctx, engine: NOKEY },
      [],
      [arrPt[0], arrPt[1]],
    ))!;
    assert(
      Lf.cars.length >= 2 &&
        Lf.cars[0].idx === 1000 &&
        fd.length >= 1 &&
        fd.every((x) => x.s >= Lf.cars[1].s0 && x.s <= Lf.cars[1].s1) &&
        pn.nearest === 'sectors' &&
        pn.board!.door &&
        pn.board!.idx >= 1000 &&
        secs.includes(pn.board!.door.sector!) &&
        laySecs.cars.every((car) =>
          doorsOf(laySecs, car.idx).every((door) => {
            const r = SR.route(
              bern,
              { entrance: BH },
              { stop: { uic: UB, ref: '7', at: door.xy, sector: door.sector } },
              {},
            );
            return !r || r.incomplete || r.seconds >= pn.board!.seconds! - 0.5;
          }),
        ) &&
        qa.nearest === 'arrival' &&
        !!qa.lay?.maxLen &&
        dist(qa.board!.door!.xy, [arrPt[0], arrPt[1]]) < 60 &&
        (await planNearestDoor({ ...tNear, role: 'alight' }, ctx, secs, null)) === null,
    );
  },
);
finish('page_formation');
process.exit(0);
