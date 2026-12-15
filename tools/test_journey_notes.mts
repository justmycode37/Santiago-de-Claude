// Tests for what the journey list and sheet say about a journey besides its times (src/app/journey-notes.ts), and
// for cancelled journeys in the list (KanteJourney.plans(), src/engine-journey.ts). The engine's answers are made up,
// in the shapes the hosted engine sends (kante/engine/crates/server/src/plan.rs); offline. Exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_journey_notes.mts
import { mock } from 'node:test';
import { create } from '@bufbuild/protobuf';
import {
  AlertKind, AlertSeverity, LiveState, Mode, QuayAccess, QuayNoun, QuayPrecision, WalkKind, coord, pathOf, type Journey, type JourneyAlert, type Leg, type Line, type PlanResponse, type RideLeg, type StopCall, type Walk,
} from '../src/kante-api.ts';
import {
  JourneySchema, LegSchema, LineSchema, PlanResponseSchema, QuaySchema, RideLegSchema, StopCallSchema, WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

let prefs = { walkKmh: 4.7, maxWalkMin: 15, extraChangeMin: 0, stepFree: false };
let answer = null as PlanResponse | null;
mock.module(new URL('../src/engine.ts', import.meta.url).href, { exports: { KANTE: { plan: async () => answer, failure: () => null } } });
mock.module(new URL('../src/settings.ts', import.meta.url).href, { exports: { SETTINGS: { prefs: () => prefs, transportations: () => [] } } });

/** What these tests read of the modules (the app's modules are checked with the app, not with the tools). */
interface Ride { type: 'ride'; legs: RideLeg[]; from: StopCall; to: StopCall; stops: StopCall[] }
type Part = Ride | (Walk & { type: 'walk' });
interface J extends Journey { parts: Part[] }
interface Facts { stairsUp: number; stairsDown: number; escalators: number; lifts: number; stepFree: boolean; approximate: boolean }
interface Notes {
  rowNotes(j: J, extraMin?: number, shown?: { s: number; short: boolean }[] | null): { cancelled: boolean; flag: 'tight' | 'missed' | null; alert: JourneyAlert | null };
  changeSpares(j: J, extraMin?: number): { s: number; level: string; short: boolean }[];
  topAlerts(j: Journey): JourneyAlert[];
  walkAlerts(j: Journey, legs: Walk[]): JourneyAlert[];
  factsOf(w: Walk): Facts;
  walkFeatures(parts: { approxTo?: number | null; facts?: Facts }[], stepFreeAsked: boolean): { text: string[]; stepFree: boolean };
  stepFreeUnknown(parts: { approx?: boolean; approxTo?: number | null; approxFrom?: number | null; facts?: Facts }[], asked: boolean): boolean;
  officialShort(waitS: number | null, officialMinS?: number | null): string;
  guaranteedText(walks: readonly { guaranteed?: boolean }[]): string;
  earlyText(walkArr: number | null, rideDep: number | null): string;
  headwayText(r: { legs: RideLeg[] }): string;
  continuesAs(r: { legs: RideLeg[] }, label: (l: RideLeg) => string): RideLeg[];
  ACCESS: Partial<Record<QuayAccess, { text: string; ok: boolean }>>;
}
interface Options { list: J[]; best: J; walk: J | null }
const N: Notes = await import(new URL('../src/app/journey-notes.ts', import.meta.url).href);
const KanteJourney: { plans(from: LngLat, dest: { lngLat: LngLat }): Promise<Options | null>; walkParts?: unknown; routed(w: Walk): { facts?: Facts } | null } =
  (await import(new URL('../src/engine-journey.ts', import.meta.url).href)).KanteJourney;

// ---- a journey: walk to Thurnen's station, the S44 to Thurnen, change to bus 323 (an 86 s walk), walk on
const T = 1796025600; // 08:00
const quay = (name: string, k: number) => create(QuaySchema, { id: `q${k}`, stationId: `st${k}`, stationName: name, label: '', pos: coord([7.5, 46.8 + k * 0.01]),
  precision: QuayPrecision.EDGE, noun: QuayNoun.STOP });
const call = (name: string, k: number, arr?: number, dep?: number, extra: { onRequest?: boolean } = {}): StopCall =>
  create(StopCallSchema, { seq: k, quay: quay(name, k), arr, dep, ...extra });
const line = (name: string, category: string, mode: Mode = Mode.RAIL): Line => create(LineSchema, { name, category, mode, operator: 'X' });
type RideExtra = { cancelled?: boolean; headwayS?: number; stayOnBoard?: boolean; intermediate?: StopCall[] };
const ride = (ln: Line, headsign: string, from: StopCall, to: StopCall, extra: RideExtra = {}): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, {
  line: ln, headsign, tripId: `${ln.name}-${from.seq}`, serviceDate: '2026-11-30', from, to, live: LiveState.TIMETABLE, ...extra }) } });
type WalkExtra = { officialMinS?: number; slackS?: number; stairsUp?: number; stairsDown?: number; stepFree?: boolean; lifts?: number; escalators?: number; approximate?: boolean };
const walk = (kind: WalkKind, dep: number, durationS: number, extra: WalkExtra = {}): Leg => create(LegSchema, { kind: { case: 'walk', value: create(WalkSchema, {
  kind, dep, arr: dep + durationS, durationS, distanceM: durationS,
  from: { name: 'a', pos: coord([7.5, 46.8]) }, to: { name: 'b', pos: coord([7.5, 46.81]) }, stairsUp: 0, stairsDown: 0, lifts: 0, escalators: 0, stepFree: true,
  geometry: pathOf([[7.5, 46.8], [7.5, 46.81]]), levels: [{ level: 0 }, { level: 0 }], ...extra }) } });
/** The ride or the walk of a leg. */
const rv = (l: Leg) => l.kind.value as RideLeg, wv = (l: Leg) => l.kind.value as Walk;
type AlertInit = { severity: AlertSeverity; kind: AlertKind; leg?: number; text: string };
function journey(legs: Leg[], alerts: AlertInit[] = [], id = 'j'): Journey {
  const first = legs[0].kind, last = legs[legs.length - 1].kind;
  const dep = first.case === 'ride' ? first.value.from!.dep! : (first.value as Walk).dep;
  const arr = last.case === 'ride' ? last.value.to!.arr! : (last.value as Walk).arr;
  return create(JourneySchema, { id, dep, arr, durationS: arr - dep, transfers: legs.filter((l) => l.kind.case === 'ride').length - 1, walkS: 0, walkM: 0, legs, alerts });
}
const s44 = ride(line('S44', 'S'), 'Thun', call('Bern', 1, undefined, T + 600), call('Thurnen, Bahnhof', 2, T + 1500));
const bus = ride(line('323', 'B', Mode.BUS), 'Schwarzenburg', call('Thurnen, Bahnhof', 3, undefined, T + 1620), call('Riggisberg', 4, T + 2400));
const change = walk(WalkKind.TRANSFER, T + 1500, 34, { officialMinS: 120, slackS: 86 });
const plan = (journeys: Journey[], walkOnly?: Journey) => { answer = create(PlanResponseSchema, { journeys, walkOnly, tookMs: 1, realtime: true }); };
const opts = async () => (await KanteJourney.plans([7.44, 46.95], { lngLat: [7.5, 46.84] }))!;
// a live time: the expected one moved by `s` from the timetable's
const late = (c: StopCall, which: 'arr' | 'dep', s: number) => {
  if (which === 'dep') { c.aimedDep ??= c.dep; c.dep = c.aimedDep! + s; } else { c.aimedArr ??= c.arr; c.arr = c.aimedArr! + s; }
  c.live = true;
};
const { warning: WARNING, severe: SEVERE, info: INFO } = { warning: AlertSeverity.WARNING, severe: AlertSeverity.SEVERE, info: AlertSeverity.INFO };

console.log('a row of the list');
{
  plan([journey([walk(WalkKind.ACCESS, T, 570), s44, change, bus], [{ severity: WARNING, kind: AlertKind.TIGHT_CHANGE, leg: 2, text: 'Tight change at Thurnen, Bahnhof: 86 s to spare after walking' }])]);
  const j = (await opts()).best;
  const n = N.rowNotes(j);
  check(N.changeSpares(j)[0].s === 86 && n.flag === 'tight', `a change with 86 s to spare after its walk is flagged tight (${N.changeSpares(j)[0].s} s, ${n.flag})`);
  check(!n.alert, 'the engine’s tight-change alert is not said again beside the flag');
  check(N.rowNotes(j, 2).flag === 'tight' && N.changeSpares(j, 2)[0].short, 'less than the extra change time of Settings: tight, short');
  // live data is written into the rides' stops (applyTrip())
  const [train, coach] = j.parts.filter((p): p is Ride => p.type === 'ride');
  late(coach.from, 'dep', 300);
  check(N.rowNotes(j).flag === null, 'the bus five minutes late: the change is easy, no flag');
  late(coach.from, 'dep', -60); late(train.to, 'arr', 60);
  check(N.rowNotes(j).flag === 'missed', 'the train a minute late and the bus a minute early: missed');
  // the journey the sheet shows: its change as the sheet times it (a station model's walk, shorter than the engine's)
  check(N.rowNotes(j, 0, [{ s: 240, short: false }]).flag === null, 'the shown journey: the sheet’s 4 min to spare, not the engine’s walk: no flag');
  check(N.rowNotes(j, 0, [{ s: 90, short: false }, { s: 600, short: false }]).flag === 'tight', 'the shown journey: its tightest change, by the sheet');
}
{
  const j = journey([s44, change, bus], [
    { severity: INFO, kind: AlertKind.DELAY, leg: 0, text: 'S44 is about 3 min late' },
    { severity: WARNING, kind: AlertKind.PLATFORM_CHANGE, leg: 2, text: 'Bay changed at Thurnen, Bahnhof: now bay B (was A)' },
    { severity: SEVERE, kind: AlertKind.CANCELLED, leg: 2, text: '323 to Schwarzenburg is cancelled' }]);
  const n = N.rowNotes({ ...j, parts: [] } as J);
  check(n.alert?.kind === AlertKind.PLATFORM_CHANGE, `the most serious alert the row does not show otherwise: the changed bay at the change (${n.alert?.kind})`);
  const firstPl = journey([s44, change, bus], [{ severity: WARNING, kind: AlertKind.PLATFORM_CHANGE, leg: 0, text: 'Platform changed at Bern: now platform 7 (was 6)' }]);
  check(!N.rowNotes({ ...firstPl, parts: [] } as J).alert, 'the first ride’s changed platform: the row’s platform shows it, no line');
  check(!N.rowNotes({ ...journey([s44]), parts: [] } as J).alert, 'no alert: no line');
  const door = journey([s44, walk(WalkKind.EGRESS, T + 1500, 240)], [{ severity: WARNING, kind: AlertKind.OTHER, leg: 1, text: 'No step-free way is known at Schwalmernstrasse 4' }]);
  check(!N.rowNotes({ ...door, parts: [] } as J).alert, 'one about a walk (the destination’s door, the same on every row): said at the walk, not on the row');
  const atChange = journey([s44, change, bus], [{ severity: WARNING, kind: AlertKind.OTHER, leg: 1, text: 'No step-free way is known at Thurnen, Bahnhof' }]);
  check(N.rowNotes({ ...atChange, parts: [] } as J).alert?.leg === 1, 'one about a change’s walk (this journey’s own): on the row');
}

console.log('cancelled journeys in the list');
{
  const cancelled = journey([ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + 360), call('Zürich HB', 9, T + 3900), { cancelled: true })],
    [{ severity: SEVERE, kind: AlertKind.CANCELLED, leg: 0, text: 'IC8 to Zürich HB is cancelled' }], 'c');
  const sound = journey([ride(line('IR', 'IR'), 'Zürich HB', call('Bern', 1, undefined, T + 420), call('Zürich HB', 9, T + 4200))], [], 's');
  const later = journey([ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + 2160), call('Zürich HB', 9, T + 5700))], [], 'l');
  const missed = journey([s44, change, bus], [{ severity: SEVERE, kind: AlertKind.MISSED_CONNECTION, leg: 1, text: 'You will miss this change' }], 'm');
  plan([cancelled, sound, later, missed]);
  const o = await opts();
  check(o.list.map((j) => j.id).join() === 'c,s,l', `the cancelled one stays, the missed one goes (${o.list.map((j) => j.id).join()})`);
  check(o.best.id === 's', `never the one shown first (${o.best.id})`);
  check(N.rowNotes(o.list[0]).cancelled && !N.rowNotes(o.list[1]).cancelled, 'its row says Cancelled');
  check(N.rowNotes(o.list[0]).alert === null, 'the cancelled alert is said by "Cancelled", not again');
  // a cancelled journey that would beat a sound one outright (leaves later, arrives sooner) does not push it out
  const fast = journey([ride(line('IC8', 'IC'), 'Zürich HB', call('Bern', 1, undefined, T + 480), call('Zürich HB', 9, T + 3600), { cancelled: true })], [], 'f');
  plan([sound, fast]);
  check((await opts()).list.map((j) => j.id).join() === 's,f', 'a cancelled journey pushes no other out of the list');
  plan([cancelled]);
  check((await opts()).best.id === 'c', 'only cancelled ones: shown all the same');
  const both = journey(cancelled.legs, [...(cancelled.alerts || []), { severity: SEVERE, kind: AlertKind.MISSED_CONNECTION, leg: 0, text: 'You will miss this change' }], 'b');
  plan([both, sound]);
  check((await opts()).list.map((j) => j.id).join() === 'b,s', 'a cancelled one that also misses a change: still listed as cancelled');
  const onFoot = journey([walk(WalkKind.DIRECT, T, 4000)], [], 'w');
  plan([cancelled], onFoot);
  check((await opts()).best.id === 'w', 'only cancelled rides and a slower walk: the walk, which runs');
}

console.log('the engine’s alerts in the sheet');
{
  const unsure: AlertInit = { severity: WARNING, kind: AlertKind.OTHER, leg: 0, text: 'No step-free way is known at Bern: this walk is guessed there' };
  const legs: Leg[] = [walk(WalkKind.ACCESS, T, 570), s44, change, bus];
  const j = journey(legs, [
    { severity: SEVERE, kind: AlertKind.CANCELLED, leg: 3, text: '323 to Schwarzenburg is cancelled' },
    { severity: INFO, kind: AlertKind.TIGHT_CHANGE, leg: 2, text: 'Change at Thurnen is shorter than the official minimum (2 min)' },
    { severity: WARNING, kind: AlertKind.TIGHT_CHANGE, leg: 2, text: 'Tight change at Thurnen' },
    { severity: INFO, kind: AlertKind.LONG_WALK, leg: 0, text: 'The walk to the first stop is longer than your maximum walk of 15 min' },
    unsure,
    { severity: WARNING, kind: AlertKind.OTHER, text: 'Something about the whole journey' }]);
  const top = N.topAlerts(j).map((a) => a.text);
  check(top.join(' | ') === 'Something about the whole journey', `at the top: what is about no walk; not the cancelled ride, which its ride says (${top.join(' | ')})`);
  check(N.walkAlerts(j, [wv(legs[0])])[0]?.text === unsure.text, 'about a walk: said at that walk');
  check(N.walkAlerts(j, [wv(legs[2])]).length === 0, 'the change’s tight and official alerts: said by its own lines, by the live times');
  check(N.topAlerts(journey([s44])).length === 0, 'no alerts: nothing at the top');
}

console.log('walks');
{
  const w = walk(WalkKind.TRANSFER, T, 122, { stairsUp: 30, stairsDown: 42, stepFree: false });
  check(N.walkFeatures([{ facts: N.factsOf(wv(w)) }], false).text.join(', ') === '30 steps up, 42 steps down', 'steps up and down');
  const lift = N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.TRANSFER, T, 437, { lifts: 1, escalators: 2 }))) }], false);
  check(lift.text.join(', ') === '2 escalators, lift' && lift.stepFree, `escalators and a lift, and no steps: step-free (${lift.text.join(', ')})`);
  const flat = N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.ACCESS, T, 300))) }], false);
  check(!flat.text.length && !flat.stepFree, 'a flat walk with nothing on it: nothing said');
  check(N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.ACCESS, T, 300))) }], true).stepFree, 'asked for step-free ways: a flat walk says it is');
  check(!N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.ACCESS, T, 300))) }, {}], true).stepFree, 'part of it not the engine’s (a station model): not said');
  check(!N.walkFeatures([{ facts: N.factsOf(wv(walk(WalkKind.ACCESS, T, 300, { approximate: true }))) }], true).stepFree, 'no path (a straight line): not said');
  check(!N.walkFeatures([{ approxTo: 3, facts: N.factsOf(wv(walk(WalkKind.ACCESS, T, 300))) }], true).stepFree, 'its end a guess (step-free access not checked there): not said');
  // the engine's walk as the sheet keeps it carries what is on it (KanteJourney.routed(), as PlanWalk answers)
  check(KanteJourney.routed(wv(walk(WalkKind.TRANSFER, T, 122, { stairsUp: 30 })))!.facts!.stairsUp === 30, 'a routed walk carries the engine’s count');
  check(KanteJourney.routed(wv(walk(WalkKind.ACCESS, T, 300, { approximate: true })))!.facts!.approximate, '…and one without a path, that it has none');
  check(N.stepFreeUnknown([{ approxTo: 3 }], true) && N.stepFreeUnknown([{ approx: true }], true), 'asked for step-free ways, a guessed stretch: not checked');
  check(!N.stepFreeUnknown([{ approxTo: 3 }], false) && !N.stepFreeUnknown([{}], true), 'not asked, or all of it mapped: nothing said');
  check(N.officialShort(300, 420) === 'Shorter than the official 7 min change time here', 'a 5 min change where the official time is 7 min');
  check(N.officialShort(420, 420) === '' && N.officialShort(300, undefined) === '', 'as long as the official time, or none known: nothing said');
  check(N.guaranteedText([{ guaranteed: false }, { guaranteed: true }]) === 'Guaranteed connection', 'a change the timetable guarantees says so');
  check(N.guaranteedText([{}, { guaranteed: false }]) === '' && N.guaranteedText([]) === '', 'any other change: nothing said');
  check(N.earlyText(T * 1000, (T + 200) * 1000) === 'to be there 3 min early', 'there 200 s before the ride leaves: 3 min early');
  check(N.earlyText(T * 1000, (T + 30) * 1000) === '', 'there half a minute before (as the engine plans it): nothing said');
}

console.log('rides');
{
  check(N.headwayText({ legs: [rv(ride(line('', 'FUN', Mode.FUNICULAR), 'Gurten Kulm', call('Wabern', 1, undefined, T), call('Gurten Kulm', 2, T + 300), { headwayS: 900 }))] })
    === 'Runs about every 15 min; times are approximate', 'a funicular every 15 min (the Gurtenbahn)');
  check(N.headwayText({ legs: [rv(s44)] }) === '', 'to a timetable: nothing said');
  const label = (l: RideLeg) => l.line?.name || '';
  const re1 = rv(ride(line('RE1', 'RE'), 'Bern', call('Frutigen', 1, undefined, T), call('Spiez', 2, T + 900)));
  const same = rv(ride(line('RE1', 'RE'), 'Bern', call('Spiez', 2, T + 900, T + 960), call('Bern', 3, T + 2700), { stayOnBoard: true }));
  check(N.continuesAs({ legs: [re1, same] }, label).length === 0, 'the same line to the same place (a train that joins another at Spiez): nothing said');
  const other = rv(ride(line('RE2', 'RE'), 'Bern', call('Spiez', 2, T + 900, T + 960), call('Bern', 3, T + 2700), { stayOnBoard: true }));
  const g = N.continuesAs({ legs: [re1, other] }, label);
  check(g.length === 1 && g[0] === other, 'goes on as RE2 at Spiez: said, with the line');
  check(N.ACCESS[QuayAccess.AUTONOMOUS]!.text === 'Step-free boarding' && N.ACCESS[QuayAccess.AUTONOMOUS]!.ok && !N.ACCESS[QuayAccess.ASSISTED_ON_NOTICE]!.ok, 'boarding: step-free, or help to book');
  // a stop on request stays one in the ride's stops
  plan([journey([ride(line('B', 'B', Mode.BUS), 'X', call('A', 1, undefined, T), call('C', 3, T + 600), { intermediate: [call('B', 2, T + 300, T + 300, { onRequest: true })] })])]);
  const r = (await opts()).best.parts[0] as Ride;
  check(r.stops[1].onRequest === true, 'a stop on request is marked in the ride’s stops');
}

console.log('a minute in hand at changes for slower and step-free walkers (known bugs: "0 s to spare")');
{
  const KJ = (await import(new URL('../src/engine-journey.ts', import.meta.url).href)).KanteJourney as { options(): { transferMarginS: number } };
  const margin = (p: Partial<typeof prefs> & { wheelchair?: boolean }) => { const was = prefs; prefs = { ...prefs, ...p }; try { return KJ.options().transferMarginS; } finally { prefs = was; } };
  check(margin({}) === 0, 'normal speed, stairs fine: no margin asked for (as before)');
  check(margin({ walkKmh: 3 }) === 60 && margin({ walkKmh: 4 }) === 60, 'slow and relaxed: a minute');
  check(margin({ stepFree: true }) === 60 && margin({ wheelchair: true }) === 60, 'step-free, wheelchair: a minute');
  check(margin({ walkKmh: 3, extraChangeMin: 3 }) === 180, 'more extra change time set: that');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
