// Tests for the journey from on board a vehicle (KanteJourney.onboard(), src/engine-journey.ts): what is asked of the
// engine, which of its journeys are offered, and the first ride drawn from the stop you passed last. The engine's
// answer is made up; offline. Exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_onboard.mts
import { mock } from 'node:test';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import {
  AlertKind, AlertSeverity, LiveState, Mode, QuayPrecision, WalkKind, coord, lls, pathOf, type Journey, type Leg, type PlanRequest, type PlanResponse, type RideLeg, type StopCall, type Trip,
} from '../src/kante-api.ts';
import {
  JourneyAlertSchema, JourneySchema, LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, StopCallSchema, TripSchema,
} from '../src/gen/kante/v1/engine_pb.js';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- a bus with six stops, 500 m apart going east, two minutes from stop to stop; now it is between stops 2 and 3
const now = Math.floor(Date.now() / 1000), t0 = now - 300;
const ll = (k: number): LngLat => [7.40 + k * 0.0066, 46.95];
const quay = (k: number) => create(QuaySchema, { id: `q${k}`, stationId: `st${k}`, stationName: `Stop ${k}`, pos: coord(ll(k)), precision: QuayPrecision.EDGE });
const call = (k: number): StopCall => create(StopCallSchema, { seq: k, quay: quay(k), arr: k ? t0 + k * 120 - 20 : undefined, dep: k < 5 ? t0 + k * 120 : undefined });
const path: LngLat[] = [];
for (let k = 0; k <= 50; k++) path.push([7.40 + k * 0.00066, 46.95 + (k % 10 === 5 ? 0.0002 : 0)]);
const trip = create(TripSchema, { tripId: 'bus10', serviceDate: '2026-11-27', line: { name: '10', category: 'B', mode: Mode.BUS, operator: 'X' }, headsign: 'East',
  calls: [0, 1, 2, 3, 4, 5].map(call), path: pathOf(path), pathAt: [0, 10, 20, 30, 40, 50], straightHops: [1, 4], live: LiveState.OBSERVED,
  liveInfo: { state: LiveState.OBSERVED } });
// the engine's on-board leg: from the trip's next stop on
const rideLeg = (from: number, to: number, extra: { cancelled?: boolean; tripId?: string; intermediate?: StopCall[]; path?: string; pathAt?: number[] } = {}): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, {
  line: trip.line, headsign: 'East', tripId: 'bus10', serviceDate: '2026-11-27', from: call(from), to: call(to),
  intermediate: Array.from({ length: Math.max(0, to - from - 1) }, (_, i) => call(from + 1 + i)),
  path: pathOf(path.slice(from * 10, to * 10 + 1)), pathAt: Array.from({ length: to - from + 1 }, (_, i) => i * 10), onboard: true, live: LiveState.OBSERVED, ...extra }) } });
const egress = (dep: number): Leg => create(LegSchema, { kind: { case: 'walk', value: { kind: WalkKind.EGRESS, dep, arr: dep + 120, durationS: 120, distanceM: 150,
  from: { pos: coord([7.433, 46.95]) }, to: { pos: coord([7.434, 46.951]) }, geometry: pathOf([ll(5), [7.434, 46.951]]) } } });
const journeyOf = (id: string, legs: Leg[], arr: number, alerts: MessageInitShape<typeof JourneyAlertSchema>[] = []): Journey =>
  create(JourneySchema, { id, dep: now, arr, durationS: arr - now, transfers: 0, walkS: 120, walkM: 150, legs, alerts });

let answer = null as PlanResponse | null, sent = null as PlanRequest | null;
const asked = () => (sent!.start.case === 'onboard' ? sent!.start.value : null)!;
const features = new Set<string>();
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE: { plan: async (b: PlanRequest) => { sent = b; return answer; }, failure: () => null, ok: () => true, has: (f: string) => features.has(f) } } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, { exports: { SETTINGS: { prefs: () => ({ walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0 }), transportations: () => [] } } });
/** What these tests read of a journey and its rides (src/engine-journey.ts). */
interface Ride { type: 'ride'; from: StopCall; to: StopCall; stops: StopCall[]; legs: RideLeg[]; live: { trip?: Trip; at: number }[] }
interface Options { list: unknown[]; walk: unknown; best: { dep: number; t0: number; parts: Ride[] }; earlier: boolean; later: boolean }
interface EngineJourneys {
  onboard(trip: Trip, tripAt: number, fromSeq: number, nextSeq: number | null, dest: { lngLat: LngLat }, nowS?: number,
    via?: { kanteId?: string; lngLat?: LngLat; stayS: number } | null): Promise<Options | null>;
  ridePath(r: Ride): { path: LngLat[]; idx: number[] } | null;
}
// (a specifier TypeScript does not follow: the app's modules are checked with the app, not with the tools)
const KanteJourney: EngineJourneys = (await import(new URL('../src/engine-journey.ts', import.meta.url).href)).KanteJourney;
const dest = { lngLat: [7.434, 46.951] as LngLat };
const respond = (journeys: Journey[]) => { answer = create(PlanResponseSchema, { journeys, tookMs: 1, realtime: true }); };

console.log('what is asked');
{
  respond([journeyOf('a', [rideLeg(3, 5), egress(t0 + 580)], t0 + 700)]);
  await KanteJourney.onboard(trip, Date.now(), 2, 3, dest);
  check(asked().tripId === 'bus10' && asked().nextSeq === 3 && sent!.start.case === 'onboard', 'the trip, and the stop ahead (its arrival still to come); no start');
  await KanteJourney.onboard(trip, Date.now(), 2, 1, dest);
  check(asked().nextSeq === undefined, 'a stop ahead whose arrival has passed by the times: left to the engine');
  await KanteJourney.onboard(trip, Date.now(), 2, null, dest);
  check(asked().nextSeq === undefined, 'no stop ahead known: left to the engine');
  check(!sent!.via?.length, 'no via station: none asked');
  await KanteJourney.onboard(trip, Date.now(), 2, 3, dest, undefined, { kanteId: 'st:v', stayS: 600 });
  check(sent!.via?.length === 1 && sent!.via[0].station === 'st:v' && sent!.via[0].stayS === 600 && asked().tripId === 'bus10',
    'the via station still ahead: asked through, with its stay');
  // an engine that plans through any place ("via_place"): the place, by its position (a station by its id too)
  features.add('via_place');
  await KanteJourney.onboard(trip, Date.now(), 2, 3, dest, undefined, { lngLat: [7.56, 46.48], stayS: 1800 });
  const v = sent!.via[0];
  check(sent!.via.length === 1 && !v.station && v.place?.pos?.lonE7 === 75600000 && v.place.id === undefined && v.stayS === 1800,
    'a via place (a dropped pin): asked through by its position, with its stay');
  await KanteJourney.onboard(trip, Date.now(), 2, 3, dest, undefined, { kanteId: 'st:v', lngLat: [7.56, 46.48], stayS: 0 });
  check(sent!.via[0].place?.id === 'st:v' && !sent!.via[0].station, 'a station as a via place: by its id');
  features.delete('via_place');
}

console.log('the first ride from the stop you passed last');
{
  respond([journeyOf('a', [rideLeg(3, 5), egress(t0 + 580)], t0 + 700)]);
  const o = (await KanteJourney.onboard(trip, 1234, 2, 3, dest))!;
  const r = o.best.parts[0];
  check(r.type === 'ride' && r.from.seq === 2 && r.to.seq === 5 && r.stops.length === 4, `stops 2 to 5 (${r.from.seq}…${r.to.seq}, ${r.stops.length} stops)`);
  const way = lls(r.legs[0].path);
  check(way.length === 31 && r.legs[0].pathAt!.join() === '0,10,20,30', `its way from stop 2 on (${way.length} points, at ${r.legs[0].pathAt!.join()})`);
  check(r.legs[0].straightHops.join() === '2', `its straight hops from stop 2 on (the trip's 4th: ${r.legs[0].straightHops.join()})`);
  check(!!KanteJourney.ridePath(r), 'its way read back as the ride’s (ridePath())');
  check(o.best.dep === t0 + 240 && o.best.t0 === (t0 + 240) * 1000, 'it starts when the bus left stop 2');
  check(r.live[0].trip === trip && r.live[0].at === 1234, 'the trip’s answer is its first live data');
  check(o.list.length === 1 && o.best === o.list[0] && !o.earlier && !o.later && !o.walk, 'that journey alone, nothing earlier or later');
  // a single-stop leg (get off at the very next stop): from the stop passed last to it
  respond([journeyOf('b', [rideLeg(3, 3, { intermediate: [], path: '', pathAt: [] }), egress(t0 + 340)], t0 + 460)]);
  const o2 = (await KanteJourney.onboard(trip, 1, 2, 3, dest))!;
  const r2 = o2.best.parts[0];
  check(r2.from.seq === 2 && r2.to.seq === 3 && r2.stops.length === 2, `getting off at the next stop: stops 2 and 3 (${r2.stops.length})`);
}

console.log('what is not offered');
{
  respond([journeyOf('c', [rideLeg(3, 5, { cancelled: true }), egress(t0 + 580)], t0 + 700)]);
  check(await KanteJourney.onboard(trip, 1, 2, 3, dest) === null, 'a cancelled ride');
  respond([journeyOf('d', [rideLeg(3, 5), egress(t0 + 580)], t0 + 700, [{ severity: AlertSeverity.SEVERE, kind: AlertKind.MISSED_CONNECTION, text: '' }])]);
  check(await KanteJourney.onboard(trip, 1, 2, 3, dest) === null, 'a missed change');
  respond([journeyOf('e', [rideLeg(1, 2), egress(t0 + 220)], t0 + 340)]);
  check(await KanteJourney.onboard(trip, 1, 2, 3, dest) === null, 'getting off where you have already been');
  respond([journeyOf('f', [rideLeg(3, 5, { tripId: 'other' }), egress(t0 + 580)], t0 + 700)]);
  check(await KanteJourney.onboard(trip, 1, 2, 3, dest) === null, 'a journey that starts on another trip');
  answer = null;
  check(await KanteJourney.onboard(trip, 1, 2, 3, dest) === null, 'no journey at all');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
