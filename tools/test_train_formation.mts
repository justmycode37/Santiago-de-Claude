// Tests for src/train-formation.ts (reading the Train Formation Service's answer, where to get on) and
// src/train-layout.ts (the coaches laid along a platform of a real station model). Run: node tools/test_train_formation.mts
// The formation answers are made up in the shape of formations_full v2 (its OpenAPI description, openTdataCH).
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import { coachesFor, evuOf, loadTrain, parseFormation, parseTripFormation, publishedFrom, sectorList } from '../src/train-formation.ts';
import { fromService, type FormationAnswer } from './formation-answer.mts';
import type { RideEnd, Station3DTrain, TrainCoach, TrainEngine, TripFormationStop } from '../src/train-formation.ts';
import { layoutTrain, FILLER } from '../src/train-layout.ts';
import { SWITZERLAND, setRegions } from '../src/regions.ts';
import { create } from '@bufbuild/protobuf';
import { FormationSchema, type Formation } from '../src/gen/kante/v1/engine_pb.js';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
Object.assign(globalThis, { window: globalThis }); // (the station models load as window.STATION3D)
const loadModel = (key: string) => {
  vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', key + '.js'), 'utf8'), { filename: key + '.js' });
  return window.STATION3D![key];
};

let passed = 0, failed = 0;
function test(name: string, fn: () => void) {
  try { fn(); passed++; console.log(`  ok    ${name}`); }
  catch (e) { failed++; console.log(`  FAIL  ${name}\n        ${(e as Error).message}`); }
}
function assert(cond: unknown, msg?: string): asserts cond { if (!cond) throw new Error(msg || 'assertion failed'); }
const eq = (a: unknown, b: unknown, msg?: string) => assert(JSON.stringify(a) === JSON.stringify(b), `${msg || ''} expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`);

// ---------------------------------------------------------------- reading
test('sectorList', () => {
  eq(sectorList('A-D'), ['A', 'B', 'C', 'D']);
  eq(sectorList('AB'), ['A', 'B']);
  eq(sectorList('A,B'), ['A', 'B']);
  eq(sectorList('c–e'), ['C', 'D', 'E']);
  eq(sectorList('N/A'), []);
  eq(sectorList(''), []);
});
test('evuOf: the timetable\'s operator names', () => {
  eq(evuOf('Schweizerische Bundesbahnen SBB'), 'SBBP');
  eq(evuOf('SBB'), 'SBBP');
  eq(evuOf('BLS AG (bls)'), 'BLSP');
  eq(evuOf('Schweizerische Südostbahn (sob)'), 'SOB');
  eq(evuOf('THURBO'), 'THURBO');
  eq(evuOf('Rhätische Bahn'), 'RhB');
  eq(evuOf('Zentralbahn'), 'ZB');
  eq(evuOf('Regionalverkehr Bern-Solothurn'), null);
  eq(evuOf(''), null);
});

const BERN = { uic: 8507000, name: 'Bern' }, OLTEN = { uic: 8500218, name: 'Olten' };
type V = NonNullable<NonNullable<FormationAnswer['formations']>[number]['formationVehicles']>[number];
const veh = (position: number, sectors: string, props: NonNullable<V['vehicleProperties']>, type = 'IC2000', more: Partial<V> = {}): V => ({
  position, number: position, vehicleIdentifier: { typeCodeName: type, evn: 'x' + position },
  formationVehicleAtScheduledStops: [{ stopPoint: BERN, sectors }, { stopPoint: OLTEN, sectors: 'N/A' }],
  vehicleProperties: props, ...more,
});
const ANSWER: FormationAnswer = {
  formationsAtScheduledStops: [{
    scheduledStop: { stopPoint: BERN },
    formationShort: { vehicleGoals: [
      { fromVehicleAtPosition: 1, toVehicleAtPosition: 3, destinationStopPoint: { uic: 8500218, name: 'Olten' } },
      { fromVehicleAtPosition: 4, toVehicleAtPosition: 6, destinationStopPoint: { uic: 8500010, name: 'Basel SBB' } },
    ] },
  }],
  formations: [{
    formationVehicles: [
      veh(2, 'A,B', { number1class: 60, length: 26.8 }),
      veh(1, 'A', { length: 18.5 }, 'Re460'),
      veh(3, 'B', { number2class: 30, numberRestaurantSpace: 40 }),
      veh(4, 'C', { number2class: 110, pictoProperties: { wheelchairPicto: true } }),
      veh(5, 'C', { number2class: 110, closed: true }),
      veh(6, 'D', { number1class: 20, number2class: 80, trolleyStatus: 'Deklassiert', pictoProperties: { bikePicto: true } }),
    ],
  }, {
    // the same coaches again further on (a formation per part of the journey), and one that is not at Bern
    formationVehicles: [veh(4, 'C', { number2class: 110 }), { position: 7, vehicleIdentifier: { evn: 'x7' }, formationVehicleAtScheduledStops: [{ stopPoint: OLTEN, sectors: 'A' }] }],
  }],
};
test('parseFormation: the coaches at the stop, in order, once', () => {
  const cs = parseFormation(fromService(ANSWER), '8507000')!;
  eq(cs.map((c) => c.pos), [1, 2, 3, 4, 5, 6]);
  eq(cs.map((c) => c.kind), ['loco', 'coach', 'restaurant', 'coach', 'coach', 'coach']);
  eq(cs.map((c) => c.cls), [null, 1, 2, 2, 2, 12]);
  eq(cs[1].sectors, ['A', 'B']);
  eq(cs[0].len, 18.5);
  assert(cs[4].closed && !cs[3].closed, 'closed');
  assert(cs[5].declassed && cs[5].bike && cs[3].wheelchair, 'status and pictograms');
  eq(cs.map((c) => c.goesTo), ['Olten', 'Olten', 'Olten', 'Basel SBB', 'Basel SBB', 'Basel SBB']);
});
test('parseFormation: where the train turns or leaves coaches, the coaches leaving', () => {
  const at = (sectors: string, from: number, to: number) => ({ formationVehicleAtScheduledStops: [{ stopPoint: BERN, sectors }],
    vehicleProperties: { number2class: 100, fromStop: { uic: from }, toStop: { uic: to } } });
  const turn: FormationAnswer = { formations: [
    // arriving: 1 2 3 (3 stays here); leaving: the same two coaches the other way round, as 1 2
    { formationVehicles: [{ position: 1, vehicleIdentifier: { evn: 'a' }, ...at('A', 8500218, 8507000) }, { position: 2, vehicleIdentifier: { evn: 'b' }, ...at('B', 8500218, 8507000) }, { position: 3, vehicleIdentifier: { evn: 'c' }, ...at('C', 8500218, 8507000) }] },
    { formationVehicles: [{ position: 1, vehicleIdentifier: { evn: 'b' }, ...at('B', 8507000, 8500010) }, { position: 2, vehicleIdentifier: { evn: 'a' }, ...at('A', 8507000, 8500010) }] },
  ] };
  const cs = parseFormation(fromService(turn), 8507000)!;
  eq(cs.map((c) => c.pos + c.sectors.join('')), ['1B', '2A']);
  // where you get off: the coaches arriving, the one left here (c) among them
  const arr = parseFormation(fromService(turn), 8507000, null, true)!;
  eq(arr.map((c) => c.pos + c.sectors.join('')), ['1A', '2B', '3C']);
});
test('evuOf: ÖBB is neither SBB nor the OeBB of the service; sectorList: reversed and unsorted', () => {
  eq(evuOf('Österreichische Bundesbahnen'), null);
  eq(evuOf('ÖBB'), null);
  eq(evuOf('Oensingen-Balsthal-Bahn'), 'OeBB');
  eq(evuOf('Regionalverkehr Bern-Solothurn'), null);
  eq(sectorList('D-A'), ['A', 'B', 'C', 'D']);
  eq(sectorList('BA'), ['A', 'B']);
});
// transport.opendata.ch's /v1/formation (the shape of IC61 616 on 2026-12-09, shortened): the train turns in Bern
// and its coaches are counted anew there; a part leaves for Brig at Spiez
const tcoach = (position: number, sector: string, number: string | null, type: string, classes: number[], offers: string[] = []) =>
  ({ position, sector, number, type, classes, offers, closed: false });
const TRIP: TripFormationStop[] = [
  { station: { id: '8507493' }, coaches: [tcoach(1, 'A', null, 'locomotive', []), tcoach(2, 'B', '1', 'coach', [1], ['wheelchair', 'business']),
    tcoach(3, 'C', '2', 'coach', [2]), tcoach(4, 'D', '3', 'family', [2])], destinations: [{ id: '8500010', name: 'Basel SBB', fromPosition: 1, toPosition: 4 }] },
  { station: { id: '8507000' }, coaches: [tcoach(1, 'A', '3', 'family', [2]), tcoach(2, 'B', '2', 'coach', [2]), tcoach(3, 'C', '1', 'coach', [1], ['wheelchair']),
    tcoach(4, 'D', null, 'locomotive', []), tcoach(5, 'E', '9', 'parked', [])],
    destinations: [{ id: '8500010', name: 'Basel SBB', fromPosition: 1, toPosition: 3 }, { id: '8501609', name: 'Brig', fromPosition: 4, toPosition: 5 }] },
  { station: { id: '8500010' }, coaches: [tcoach(1, 'D', '3', 'family', [2]), tcoach(2, 'C', '2', 'coach', [2]), tcoach(3, 'B', '1', 'coach', [1])] },
];
test('parseTripFormation: the coaches at the stop, their class and sector; the same coach by its number after a turn', () => {
  const at = parseTripFormation(TRIP, '8507493', '8500010')!;
  eq(at.map((c) => `${c.pos}${c.sectors.join('')}${c.cls ?? '-'}${c.kind[0]}`), ['1A-l', '2B1c', '3C2c', '4D2c']);
  // (the locomotive has no number: it goes on with the train, which does not split here)
  eq(at.map((c) => c.reaches), [true, true, true, true]);
  eq(at.map((c) => c.id), ['pos:1@8507493', 'no:1', 'no:2', 'no:3']);
  assert(at[1].wheelchair && at[1].business && at[3].family && at[0].len === 18.5 && at[1].len === 26.5);
  const bern = parseTripFormation(TRIP, 8507000, 8500010)!;
  eq(bern.map((c) => c.id), ['no:3', 'no:2', 'no:1', 'pos:4@8507000', 'no:9']);
  // where the train splits, one without a number is not known to go on; the numbered ones are by their number
  eq(bern.map((c) => c.reaches), [true, true, true, null, false]);
  eq(bern.map((c) => c.goesTo), ['Basel SBB', 'Basel SBB', 'Basel SBB', 'Brig', 'Brig']);
  assert(bern[4].closed && bern[4].kind === 'other', 'a parked coach is closed');
  eq(coachesFor(bern, 1, false), { picks: [2], missing: null });
  // getting off where a part ends (not listed there: the answer lists the coaches leaving a stop)
  eq(parseTripFormation(TRIP, 8507000, 8501609)!.map((c) => c.reaches), [null, null, null, true, true]);
  eq(parseTripFormation(TRIP, '8503000'), null);
  eq(parseTripFormation(null, '8507000'), null);
});
test('parseTripFormation: no detail where you get off is not known, not "no coach stops there"', () => {
  const at = parseTripFormation(TRIP, '8507000', '8509000')!;
  eq(at.map((c) => c.reaches), [null, null, null, null, null]);
});
test('parseFormation: nothing for a stop it has not, or no answer', () => {
  eq(parseFormation(fromService(ANSWER), '8503000'), null);
  eq(parseFormation(null, '8507000'), null);
  eq(parseFormation(fromService({} as FormationAnswer), '8507000'), null);
});
test("parseFormation: the parts of a unit with the unit's EVN are coaches of their own (Thurbo, 9 December 2026)", () => {
  const part = (position: number, type: string, sectors: string, seats: number): V => ({ position, vehicleIdentifier: { typeCodeName: type, evn: '94 85 7 526 803-2' },
    formationVehicleAtScheduledStops: [{ stopPoint: BERN, sectors }], vehicleProperties: { number2class: seats, fromStop: BERN, toStop: OLTEN } });
  const unit: FormationAnswer = { formationsAtScheduledStops: [{ scheduledStop: { stopPoint: BERN } }, { scheduledStop: { stopPoint: OLTEN } }],
    formations: [{ formationVehicles: [part(1, 'Bt526 AKL(F)', 'C', 56), part(2, 'Re526 AKL(.)', 'C', 0), part(3, 'B526 AKL(F)', 'B,C', 56), part(4, 'ABt526 AKL(F)', 'B', 34)] }] };
  const cs = parseFormation(fromService(unit), 8507000, 8500218)!;
  eq(cs.map((c) => `${c.pos}${c.kind[0]}${c.sectors.join('')}`), ['1cC', '2lC', '3cBC', '4cB']);
  eq(new Set(cs.map((c) => c.id)).size, 4);
});
test('parseFormation: a vehicle is at a stop only within its part of the journey (SBB S 19262, 9 December 2026)', () => {
  const ZH = { uic: 8503000, name: 'Zürich HB' };
  const v = (position: number, evn: string, from: typeof BERN, to: typeof BERN, at: [typeof BERN, string][]): V => ({ position, vehicleIdentifier: { evn },
    formationVehicleAtScheduledStops: at.map(([stopPoint, sectors]) => ({ stopPoint, sectors })), vehicleProperties: { number2class: 80, fromStop: from, toStop: to } });
  // Bern → Olten one unit; at Olten a second is put in front of it; both lists of the first run to Zürich
  const two: FormationAnswer = { formationsAtScheduledStops: [{ scheduledStop: { stopPoint: BERN } }, { scheduledStop: { stopPoint: OLTEN } }, { scheduledStop: { stopPoint: ZH } }],
    formations: [
      { formationVehicles: [v(1, 'a', BERN, OLTEN, [[BERN, 'A'], [OLTEN, 'A'], [ZH, 'A']]), v(2, 'b', BERN, OLTEN, [[BERN, 'B'], [OLTEN, 'B'], [ZH, 'B']])] },
      { formationVehicles: [v(1, 'c', OLTEN, ZH, [[BERN, 'A'], [OLTEN, 'A'], [ZH, 'C']]), v(2, 'd', OLTEN, ZH, [[BERN, 'B'], [OLTEN, 'B'], [ZH, 'D']]),
        v(3, 'a', OLTEN, ZH, [[OLTEN, 'C'], [ZH, 'E']]), v(4, 'b', OLTEN, ZH, [[OLTEN, 'D'], [ZH, 'F']])] },
    ] };
  eq(parseFormation(fromService(two), 8507000)!.map((c) => c.id + c.sectors.join('')), ['aA', 'bB']);
  eq(parseFormation(fromService(two), 8503000, null, true)!.map((c) => c.id + c.sectors.join('')), ['cC', 'dD', 'aE', 'bF']);
  // from Bern the first unit does not reach Zürich in its own part (it goes on in the second)
  eq(parseFormation(fromService(two), 8507000, 8503000)!.map((c) => c.reaches), [null, null]);
});
// The engine's Formation for a train formations_full has nothing for, read from formations_stop_based's short strings
// (kante/engine/crates/server/src/formation.rs, the test a_stop_based_answer_is_read_into_vehicles: the same answer,
// these the vehicles it gives): Bern → Thun (turns) → Spiez (goes on shorter) → Interlaken Ost.
const SHORT: Formation = create(FormationSchema, {
  stops: [
    { uic: '8507000', goals: [{ fromPosition: 1, toPosition: 2, destination: 'Spiez' }, { fromPosition: 3, toPosition: 4, destination: 'Interlaken Ost' }] },
    { uic: '8507100', goals: [{ fromPosition: 3, toPosition: 4, destination: 'Interlaken Ost' }, { fromPosition: 1, toPosition: 2, destination: 'Spiez' }] },
    { uic: '8507483' }, { uic: '8507492' },
  ],
  vehicles: [
    { position: 1, shortKind: 'LK', fromUic: '8507000', toUic: '8507483', stops: [{ uic: '8507000', sectors: 'A' }, { uic: '8507100', sectors: 'E' }] },
    { position: 2, number: 11, shortKind: '1', fromUic: '8507000', toUic: '8507483', stops: [{ uic: '8507000', sectors: 'A' }, { uic: '8507100', sectors: 'E' }] },
    { position: 3, number: 12, shortKind: '2', fromUic: '8507000', toUic: '8507483', wheelchair: true, lowFloor: true, stops: [{ uic: '8507000', sectors: 'B' }, { uic: '8507100', sectors: 'D' }] },
    { position: 4, number: 13, shortKind: '2', fromUic: '8507000', toUic: '8507483', stops: [{ uic: '8507000', sectors: 'B' }, { uic: '8507100', sectors: 'D' }] },
    { position: 1, number: 13, shortKind: '2', fromUic: '8507483', toUic: '8507492', stops: [{ uic: '8507483', sectors: 'A' }] },
    { position: 2, number: 12, shortKind: '2', fromUic: '8507483', toUic: '8507492', closed: true, wheelchair: true, lowFloor: true, stops: [{ uic: '8507483', sectors: 'A' }] },
  ],
});
test('parseFormation: vehicles read from the stop-based short string (shortKind): kind, class, sector, the same coach by its number', () => {
  const bern = parseFormation(SHORT, '8507000', '8507100')!;
  eq(bern.map((c) => `${c.pos}${c.sectors.join('')}${c.cls ?? '-'}${c.kind[0]}`), ['1A-l', '2A1c', '3B2c', '4B2c']);
  eq(bern.map((c) => c.id), ['pos:1', 'no:11', 'no:12', 'no:13']);
  eq(bern.map((c) => c.goesTo), ['Spiez', 'Spiez', 'Interlaken Ost', 'Interlaken Ost']);
  assert(bern[2].wheelchair && bern[2].lowFloor && bern[1].len === 26.5 && bern[0].len === 18.5);
  eq(coachesFor(bern, 1, false), { picks: [1], missing: null });
  // where the train turns, the same coaches the other way round (the ids hold, so the coach is chosen over both ends)
  eq(parseFormation(SHORT, '8507100')!.map((c) => `${c.id}${c.sectors.join('')}`), ['pos:1E', 'no:11E', 'no:12D', 'no:13D']);
  // from Spiez: the shorter train, the closed coach
  const spiez = parseFormation(SHORT, '8507483')!;
  eq(spiez.map((c) => `${c.id}${c.closed ? '-' : ''}`), ['no:13', 'no:12-']);
  // every kind the short string writes
  const kinds = ['12', 'FA', 'K', 'CC', 'WL', 'WR', 'W1', 'W2', 'D', '?'].map((k, i) => ({ position: i + 1, shortKind: k, stops: [{ uic: '1', sectors: 'A' }] }));
  eq(parseFormation(create(FormationSchema, { vehicles: kinds }), '1')!.map((c) => `${c.kind}:${c.cls ?? '-'}`),
    ['coach:12', 'coach:2', 'other:-', 'sleeper:2', 'sleeper:-', 'restaurant:-', 'restaurant:1', 'restaurant:2', 'luggage:-', 'other:-']);
});
// one train, split: positions 1–3 go to Olten, 4–6 to Basel; where each part stops is in the per-stop list
const SPLIT: FormationAnswer = JSON.parse(JSON.stringify(ANSWER));
for (const v of SPLIT.formations![0].formationVehicles!) {
  if ((v.position || 0) >= 4) v.formationVehicleAtScheduledStops!.push({ stopPoint: { uic: 8500010, name: 'Basel SBB' }, sectors: 'N/A' });
}
const pos = (cs: TrainCoach[], r: { picks: number[] }) => r.picks.map((i) => cs[i].pos);
test('coachesFor: your class, open, a wheelchair space when needed', () => {
  const cs = parseFormation(fromService(ANSWER), 8507000)!.map((c) => ({ ...c, goesTo: null }));
  eq(pos(cs, coachesFor(cs, 1, false)), [2, 6]);
  eq(pos(cs, coachesFor(cs, 2, false)), [4, 6]);       // 5 is closed, the restaurant is not a seat
  eq(pos(cs, coachesFor(cs, 2, true)), [4]);
});
test('coachesFor: nothing when your class or a wheelchair space cannot be had', () => {
  const cs = parseFormation(fromService(ANSWER), 8507000)!.map((c) => ({ ...c, goesTo: null }));
  const only2 = cs.filter((c) => c.cls === 2 && c.kind === 'coach');
  eq(coachesFor(only2, 1, false), { picks: [], missing: 'class' });
  eq(coachesFor(cs, 1, true), { picks: [], missing: 'wheelchair' });   // no 1st class coach has wheelchair spaces
});
test('coachesFor: a train that splits — the part that stops where you get off', () => {
  const toBasel = parseFormation(fromService(SPLIT), 8507000, 8500010)!;
  eq(toBasel.map((c) => c.reaches), [false, false, false, true, true, true]);
  eq(pos(toBasel, coachesFor(toBasel, 2, false)), [4, 6]);
  eq(pos(toBasel, coachesFor(toBasel, 1, false)), [6]);
  // Olten is in every coach's list (all of them stop there): the whole train is a candidate
  const toOlten = parseFormation(fromService(SPLIT), 8507000, 8500218)!;
  eq(pos(toOlten, coachesFor(toOlten, 1, false)), [2, 6]);
  // a stop the formation does not list for any coach: not known, and the train splits: nothing recommended
  const unknown = parseFormation(fromService(SPLIT), 8507000, 8503000)!;
  assert(unknown.every((c) => c.reaches === null), 'not known');
  eq(coachesFor(unknown, 2, false), { picks: [], missing: 'portion' });
});

// ---------------------------------------------------------------- laying it out
const coach = (pos: number, sectors: string[], kind: TrainCoach['kind'] = 'coach', len = 26.8): TrainCoach => ({
  pos, number: pos, sectors, cls: kind === 'coach' ? 2 : null, kind, len, closed: false, declassed: false,
  wheelchair: false, bike: false, stroller: false, family: false, business: false, lowFloor: false, goesTo: null, reaches: null, id: "c" + pos,
});
const dist = (a: XY, b: XY) => Math.hypot(a[0] - b[0], a[1] - b[1]);
for (const [key, ref] of [['bern', '7'], ['zurich', '3'], ['basel', '1'], ['wankdorf', '1']] as const) {
  const model = loadModel(key);
  const names = [...new Set(model.sectors!.filter((s) => s.ref === ref).map((s) => s.name))].sort();
  test(`layoutTrain ${key} ${ref}: end to end, in their sectors, on the track`, () => {
    const cs = [coach(1, [names[0]], 'loco', 18.5), coach(2, [names[0]]), coach(3, [names[1]]), coach(4, [names[1]]), coach(5, [names[2]]), coach(6, [names[2]])];
    const L = layoutTrain(model, ref, { coaches: cs, sectors: [] })!;
    assert(L && !L.guessed, 'laid out on a track');
    eq(L.cars.length, cs.length);
    // end to end, each at its length
    for (let i = 0; i + 1 < L.cars.length; i++) assert(Math.abs(L.cars[i].s1 - L.cars[i + 1].s0) < 0.01, 'no gaps');
    for (const c of L.cars) assert(Math.abs(c.s1 - c.s0 - c.coach!.len) < 0.01, 'length');
    // the formation's order along the platform, either way round
    const order = L.cars.map((c) => c.coach!.pos);
    assert(JSON.stringify(order) === '[1,2,3,4,5,6]' || JSON.stringify(order) === '[6,5,4,3,2,1]', 'order ' + order);
    // each coach's middle within half a sector or so of its sector
    for (const c of L.cars) {
      const sec = L.sectors.find((s) => s.name === c.coach!.sectors[0])!, m = (c.s0 + c.s1) / 2;
      const lo = Math.min(sec.s0, sec.s1), hi = Math.max(sec.s0, sec.s1), slack = (hi - lo) / 2 + 15;
      assert(m > lo - slack && m < hi + slack, `coach ${c.coach!.pos} at ${m.toFixed(0)}, sector ${sec.name} ${lo.toFixed(0)}–${hi.toFixed(0)}`);
    }
    // on a track: a few metres from the platform's sector line, and the platform side is a unit vector
    const sm = L.sectors[0];
    assert(dist(L.at((sm.s0 + sm.s1) / 2), sm.mid) < 0.01, 'at() is the track point');
    assert(Math.abs(Math.hypot(L.side[0], L.side[1]) - 1) < 1e-6, 'side is a unit vector');
    // driving ends: the loco both, the far end coach one
    const loco = L.cars.find((c) => c.coach!.kind === 'loco')!;
    assert(loco.noseA && loco.noseB, 'loco has two cabs');
    const ends = [L.cars[0], L.cars[L.cars.length - 1]].filter((c) => c !== loco);
    assert(ends.every((c) => c.noseA || c.noseB), 'the other end has a cab');
  });
  test(`layoutTrain ${key} ${ref}: from the timetable's sectors alone`, () => {
    const L = layoutTrain(model, ref, { coaches: null, sectors: names.slice(0, 2) })!;
    const a = L.sectors.find((s) => s.name === names[0])!, b = L.sectors.find((s) => s.name === names[1])!;
    const lo = Math.min(a.s0, a.s1, b.s0, b.s1), hi = Math.max(a.s0, a.s1, b.s0, b.s1);
    assert(L.cars.length >= 2, 'some coaches');
    assert(Math.abs(L.cars[0].s0 - lo) < 0.01 && Math.abs(L.cars[L.cars.length - 1].s1 - hi) < 0.01, 'they fill the sectors');
    assert(L.cars.every((c, i) => c.coach === null && c.idx === FILLER + i), 'no coach data: numbered from FILLER along the platform');
  });
}
test('layoutTrain: the end sectors reach the ends (sector points only), coaches keep their length everywhere', () => {
  for (const key of ['zurich', 'basel', 'luzern', 'lausanne', 'geneve', 'bern', 'wankdorf']) {
    const model = loadModel(key);
    for (const ref of [...new Set(model.sectors!.map((s) => s.ref))]) {
      const names = [...new Set(model.sectors!.filter((s) => s.ref === ref).map((s) => s.name))].sort();
      const cs = Array.from({ length: 12 }, (_, i) => coach(i + 1, [names[Math.min(names.length - 1, Math.floor(i * names.length / 12))]]));
      const L = layoutTrain(model, ref, { coaches: cs, sectors: [] });
      if (!L) continue;
      const lo = Math.min(...L.sectors.map((s) => Math.min(s.s0, s.s1)));
      assert(Math.abs(lo) < 0.01, `${key} ${ref}: the first sector starts at the edge's start (${lo.toFixed(1)})`);
      for (const c of L.cars) assert(Math.abs(dist(c.a, c.b) - 26.8) < 3, `${key} ${ref}: coach ${c.coach!.pos} drawn ${dist(c.a, c.b).toFixed(1)} m long`);
    }
  }
});
test('layoutTrain: a platform without sectors in the model', () => {
  const model = loadModel('bern');
  eq(layoutTrain(model, '999', { coaches: null, sectors: ['A'] }), null);
});

// ---------------------------------------------------------------- how full
// The engine's forecast comes with the plan; where it has none (or no "occupancy"), transport.opendata.ch's board.
{
  const end = (uic: string): RideEnd => ({ uic, ref: '7', sectors: 'A-D', name: 'Bern', key: null, walk: null, ll: null, heading: null });
  const train = (n: string, occupancy?: Station3DTrain['occupancy']): Station3DTrain => ({
    id: 'trip-' + n, mode: 'train', role: 'board', board: end('8507000'), alight: end('8503000'), through: true, number: n,
    operator: 'Unknown Railway', category: 'IC', line: 'IC8', headsign: 'Zürich HB', date: '2026-12-10', dep: 1_797_000_000,
    uic: '8507000', ref: '7', sectors: 'A-D', ...(occupancy !== undefined ? { occupancy } : {}),
  });
  const engine = (has: string[]): TrainEngine => ({ base: '', formation: () => Promise.reject(new Error('none')), has: (f) => has.includes(f) });
  const asked: string[] = [];
  globalThis.fetch = (async (url: string) => {
    asked.push(url);
    return new Response(JSON.stringify({ stationboard: [{ name: '20900', stop: { departure: new Date(1_797_000_000e3).toISOString(), prognosis: { capacity1st: 1, capacity2nd: 3 } } }] }));
  }) as typeof fetch;
  const a = await loadTrain(train('900', { first: 2, second: null }), engine(['occupancy']));
  test('crowd: the engine\'s forecast when it lists "occupancy", no station board asked', () => {
    eq([a.crowd, a.crowdVia, asked.length], [{ first: 2, second: null }, undefined, 0]);
  });
  const b = await loadTrain(train('20900', null), engine([]));
  test('crowd: from an engine without "occupancy", the station board', () => {
    eq([b.crowd, b.crowdVia, asked.length], [{ first: 1, second: 3 }, 'transport.opendata.ch', 1]);
  });
  const c = await loadTrain({ ...train('20900', null), id: 'trip-20900-tpf' }, engine(['occupancy']));
  test("crowd: the engine has no forecast for this train (TPF's): the station board", () => {
    // (the same train from the same stop at the same time: the board's answer is kept, not asked for again)
    eq([c.crowd, c.crowdVia, asked.length], [{ first: 1, second: 3 }, 'transport.opendata.ch', 1]);
  });
  // Germany (and Austria) publish neither in the open (plan decision 12): an engine covering it lists neither for its
  // region, and nothing is asked for
  setRegions([SWITZERLAND, { ...SWITZERLAND, id: 'de', countries: ['de'], features: new Set(['live', 'platforms']) }]);
  let formations = 0;
  const de = (uic: string) => ({ ...end(uic), name: 'Frankfurt (Main) Hbf' });
  const d = await loadTrain({ ...train('571', null), id: 'trip-ice-571', operator: 'DB Fernverkehr AG', category: 'ICE', line: 'ICE571',
    board: de('8000105'), alight: de('8000261'), uic: '8000105' }, { ...engine(['occupancy']), formation: () => { formations++; return Promise.reject(new Error('none')); } });
  test('Germany: no coach order and no crowding asked for, nor shown', () => {
    eq([d.coaches, d.crowd, d.missing, d.retry, formations, asked.length], [null, null, 'operator', undefined, 0, 1]);
  });
  // (stream H) the same by the trip's feed: a train of the German feed boarded at a Swiss station is not asked for
  // either (the Swiss services know the Swiss feed's trips); one of the Swiss feed there is, as ever
  const feeds = { ...SWITZERLAND, id: 'de', countries: ['de'], features: new Set(['live', 'platforms']), feeds: [{ id: 'delfi', name: 'DELFI', version: '', validFrom: '', validTo: '', live: false }] };
  setRegions([SWITZERLAND, feeds]);
  const e = await loadTrain({ ...train('74', null), id: 'trip-ice-74', operator: 'Schweizerische Bundesbahnen SBB', feed: 'delfi' }, { ...engine([]), base: 'http://engine', formation: () => { formations++; return Promise.reject(new Error('none')); } });
  test('a train of the German feed boarded in Bern: no coach order and no crowding asked for', () => {
    eq([e.coaches, e.crowd, e.missing, formations, asked.length], [null, null, 'operator', 0, 1]);
  });
  const f = await loadTrain({ ...train('75', null), id: 'trip-ic-75', operator: 'Schweizerische Bundesbahnen SBB', feed: 'ch' }, { ...engine([]), base: 'http://engine', formation: () => { formations++; return Promise.reject(new Error('none')); } });
  test('a train of the Swiss feed boarded in Bern: both asked for, as before', () => {
    eq([formations, asked.length >= 2], [1, true]);
    eq(f.coaches, null);
  });
  setRegions(null);
}

{
  // The service says a coach order is published three hours before the train starts its trip, but writes
  // that time as when the trip starts plus three hours (a R 16 leaving Chur 13:08: "16:08"). (known bugs P4)
  const dep = Date.parse('2026-12-11T13:08:00+01:00') / 1000;
  const at = (iso: string | null) => (iso ? new Date(iso).toLocaleTimeString('de-CH', { timeZone: 'Europe/Zurich', hour: '2-digit', minute: '2-digit' }) : null);
  test('coach order not published yet: "from" three hours before, not after, the train starts', () => {
    eq(at(publishedFrom('2026-12-11T16:08:00+0100', dep)), '10:08');
  });
  test('coach order not published yet: a time before the train leaves stays as it is', () => {
    eq(publishedFrom('2026-12-11T10:08:00+0100', dep), '2026-12-11T10:08:00+0100');
  });
  test('coach order not published yet: a time that fits neither way, or is no time, is not shown', () => {
    eq([publishedFrom('2026-12-11T23:00:00+0100', dep), publishedFrom(null, dep), publishedFrom('nonsense', dep)], [null, null, null]);
  });
  test('coach order not published yet: without the departure, as the service says', () => {
    eq(publishedFrom('2026-12-11T16:08:00+0100', null), '2026-12-11T16:08:00+0100');
  });
}

console.log(`\n${passed} passed, ${failed} failed`);
// (exits: loadTrain keeps its answers for three minutes on a timer)
process.exit(failed ? 1 : 0);
