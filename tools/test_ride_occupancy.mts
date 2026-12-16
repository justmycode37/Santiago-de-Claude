// How full a ride is expected to be (a call's `occupancy`, src/engine-journey.ts) where its vehicle goes on as another
// trip and the trips' live answers come in: the forecast is the departure's ("from this stop on"), so at the stop where
// the trip changes it is the next trip's, whatever the trip before says of its arrival there, and a live answer without
// a forecast keeps the plan's. The trips are made up; offline. Exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_ride_occupancy.mts
import { mock } from 'node:test';
import { create } from '@bufbuild/protobuf';
import { Mode, QuayPrecision, coord, type RideLeg, type StopCall, type Trip } from '../src/kante-api.ts';
import { RideLegSchema, StopCallSchema, TripSchema } from '../src/gen/kante/v1/engine_pb.js';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE: { plan: async () => null, failure: () => null } } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, { exports: { SETTINGS: { prefs: () => ({}), transportations: () => [] } } });
interface Ride { stops: StopCall[] }
interface EngineJourneys { ride(legs: RideLeg[]): Ride; applyTrip(ride: Ride, n: number, trip: Trip): void }
const KanteJourney: EngineJourneys = (await import(new URL('../src/engine-journey.ts', import.meta.url).href)).KanteJourney;

// ---- a train A → B → C that goes on at C as another trip, C → D → E: one ride of two legs, five stops
const t0 = 1_800_000_000;
const quay = (k: number) => ({ id: `q${k}`, stationId: `st${k}`, stationName: `Stop ${k}`, pos: coord([7.4 + k * 0.01, 46.95]), precision: QuayPrecision.EDGE });
const occ = (first: number, second: number) => ({ first, second });
type Occ = ReturnType<typeof occ> | undefined;
const call = (k: number, seq: number, o: Occ, ends: { arr?: boolean; dep?: boolean } = {}): StopCall => create(StopCallSchema, {
  seq, quay: quay(k), arr: ends.arr === false ? undefined : t0 + k * 600 - 60, dep: ends.dep === false ? undefined : t0 + k * 600, occupancy: o });
const line = { name: 'IR15', category: 'IR', mode: Mode.RAIL, operator: 'SBB' };
// trip 1 calls at A(1) B(2) C(3) and goes on beyond (the traveller stays on board at C, where it becomes trip 2)
const leg1 = (oC: Occ) => create(RideLegSchema, { line, headsign: 'E', tripId: 't1', from: call(0, 1, occ(1, 1), { arr: false }),
  intermediate: [call(1, 2, occ(1, 2))], to: call(2, 3, oC) });
// trip 2 calls at C(1) D(2) E(3)
const leg2 = () => create(RideLegSchema, { line, headsign: 'E', tripId: 't2', stayOnBoard: true, from: call(2, 1, occ(2, 3)),
  intermediate: [call(3, 2, occ(1, 2))], to: call(4, 3, undefined, { dep: false }) });
const second = (s: StopCall | undefined) => s?.occupancy?.second;

console.log('the plan');
{
  const ride = KanteJourney.ride([leg1(occ(1, 1)), leg2()]);
  check(ride.stops.length === 5, 'one ride, five stops (C once)');
  check(second(ride.stops[2]) === 3, 'at C, where the trip changes: the next trip\'s forecast (it is the departure\'s)');
  const without = KanteJourney.ride([leg1(occ(1, 1)), create(RideLegSchema, { ...leg2(), from: call(2, 1, undefined) })]);
  check(without.stops[2].occupancy == null, 'the next trip has none at C: none (not the trip before\'s, for after the traveller stays on)');
}

console.log('live answers');
{
  const ride = KanteJourney.ride([leg1(occ(1, 1)), leg2()]);
  // trip 1's answer: its arrival at C, with its own forecast for the stretch after C (another way than the traveller's)
  KanteJourney.applyTrip(ride, 0, create(TripSchema, { tripId: 't1', line, calls: [call(0, 1, occ(1, 2)), call(1, 2, occ(1, 1)), call(2, 3, occ(1, 1)), call(9, 4, occ(1, 1))] }));
  check(second(ride.stops[2]) === 3, 'the trip before\'s answer does not overwrite the forecast at C');
  check(second(ride.stops[0]) === 2 && second(ride.stops[1]) === 1, 'it updates the stops it leaves from');
  KanteJourney.applyTrip(ride, 0, create(TripSchema, { tripId: 't1', line, calls: [call(0, 1, undefined), call(1, 2, undefined), call(2, 3, undefined)] }));
  check(second(ride.stops[2]) === 3, 'nor does one without a forecast clear it');
  check(second(ride.stops[0]) === 2 && second(ride.stops[1]) === 1, 'an answer without a forecast keeps the one there was');
  // trip 2's answer: its departure from C is the stop's
  KanteJourney.applyTrip(ride, 1, create(TripSchema, { tripId: 't2', line, calls: [call(2, 1, occ(1, 1)), call(3, 2, occ(3, 3)), call(4, 3, undefined)] }));
  check(second(ride.stops[2]) === 1 && second(ride.stops[3]) === 3, 'the next trip\'s answer updates C and the stops after');
  KanteJourney.applyTrip(ride, 1, create(TripSchema, { tripId: 't2', line, calls: [call(2, 1, undefined), call(3, 2, undefined), call(4, 3, undefined)] }));
  check(second(ride.stops[2]) === 1 && second(ride.stops[3]) === 3, 'and one of it without a forecast keeps them');
  check(ride.stops[2].arr === t0 + 2 * 600 - 60 && ride.stops[2].dep === t0 + 2 * 600, 'C keeps the trip before\'s arrival and the next one\'s departure');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
