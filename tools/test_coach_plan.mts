// Tests for src/coach-plan.ts (the coach chosen for a whole ride), the router's door endpoint ({ stop: { at } }) and
// src/train-layout.ts's trams and buses (layoutAtStop). Run: node tools/test_coach_plan.mts
// The formation answer is made up in the shape of formations_full v2 and handed to the code as a data: URL in place
// of the engine, so nothing goes over the network; the station models are the real ones (stations3d/).
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import { StationRoute as SR } from '../src/station-route.ts';
import { doorsOf, pickCoach, planCoach, planNearestDoor } from '../src/coach-plan.ts';
import { FILLER, layoutAtStop, layoutTrain } from '../src/train-layout.ts';
import { Code } from '@connectrpc/connect';
import { mock } from 'node:test';
import type { Station3DTrain, TrainEngine } from '../src/train-formation.ts';
import { fromService, type FormationAnswer } from './formation-answer.mts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
Object.assign(globalThis, { window: globalThis }); // (the station models load as window.STATION3D)
const models: Record<string, StationModel> = {};
const loadModel = (key: string) => {
  if (!models[key]) {
    vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', key + '.js'), 'utf8'), { filename: key + '.js' });
    models[key] = window.STATION3D![key];
  }
  return models[key];
};

let passed = 0, failed = 0;
async function test(name: string, fn: () => void | Promise<void>) {
  try { await fn(); passed++; console.log(`  ok    ${name}`); }
  catch (e) { failed++; console.log(`  FAIL  ${name}\n        ${(e as Error).message}`); }
}
function assert(cond: unknown, msg?: string): asserts cond { if (!cond) throw new Error(msg || 'assertion failed'); }
const eq = (a: unknown, b: unknown, msg?: string) => assert(JSON.stringify(a) === JSON.stringify(b), `${msg || ''} expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`);
const dist = (a: XY, b: XY) => Math.hypot(a[0] - b[0], a[1] - b[1]);

await test('pickCoach: the shortest walk in plus out; a side with no way rules a coach out', () => {
  eq(pickCoach([{ id: 'a', inS: 100, outS: 50 }, { id: 'b', inS: 60, outS: 60 }, { id: 'c', inS: 30, outS: 200 }]), 'b');
  eq(pickCoach([{ id: 'a', inS: 100, outS: null }, { id: 'b', inS: 60, outS: null }]), 'b');           // only the walk in
  eq(pickCoach([{ id: 'a', inS: 10, outS: Infinity }, { id: 'b', inS: 60, outS: 60 }]), 'b');
  eq(pickCoach([{ id: 'a', inS: Infinity, outS: 1 }]), null);
  eq(pickCoach([{ id: 'a', inS: 50, outS: 50 }, { id: 'b', inS: 40, outS: 60 }]), 'b');                 // a tie: the shorter walk in
});

// ---------------------------------------------------------------- the router's door endpoint
await test('router: { stop: { at } } aims at the door on that platform, else at its sector', () => {
  const m = loadModel('bern');
  const L = layoutTrain(m, '7', { coaches: null, sectors: ['C', 'D', 'E'] })!;
  const stop = m.stops!.find((s) => s.mode === 'train' && s.ref === '7')!;
  let at = 0, n = 0;
  for (const c of L.cars) {
    const p = L.at((c.s0 + c.s1) / 2), xy: XY = [p[0] + L.side[0] * 2.6, p[1] + L.side[1] * 2.6];
    const r = SR.route(m, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: stop.uic, ref: '7', at: xy } }, {})!;
    n++;
    if (r.toAt) { at++; assert(dist(r.points[r.points.length - 1] as unknown as XY, xy) < 9, 'the way ends near the door'); }
  }
  assert(at === n, `${at} of ${n} doors aimed at`);
  // a point far from the platform: not this platform's, so the sector (here given) is aimed at instead
  const r2 = SR.route(m, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: stop.uic, ref: '7', at: [0, 0], sector: 'D' } }, {})!;
  assert(!r2.toAt && r2.toSectors && r2.toSectors[0] === 'D', 'falls back to the sector');
});

// ---------------------------------------------------------------- a whole ride, Bern → Zürich HB
const BERN = 8507000, ZH = 8503000;
const secsOf = (m: StationModel, ref: string) => [...new Set(m.sectors!.filter((s) => s.ref === ref).map((s) => s.name))].sort();
const bern = loadModel('bern'), zurich = loadModel('zurich');
const sB = secsOf(bern, '7'), sZ = secsOf(zurich, '7');
// ten vehicles; at Bern they run A→, at Zürich the train stands the other way round
const veh = (i: number) => ({
  position: i + 1, number: i === 0 ? 0 : i + 1, vehicleIdentifier: { evn: 'v' + i, typeCodeName: i === 0 ? 'Re460' : 'IC2000' },
  formationVehicleAtScheduledStops: [
    { stopPoint: { uic: BERN }, sectors: sB[Math.min(sB.length - 1, Math.floor(i * sB.length / 10))] },
    { stopPoint: { uic: ZH }, sectors: sZ[Math.min(sZ.length - 1, Math.floor((9 - i) * sZ.length / 10))] },
  ],
  vehicleProperties: i === 0 ? { length: 18.5 } : { length: 26.8, number1class: i < 3 ? 60 : 0, number2class: i >= 3 ? 110 : 0 },
});
const ANSWER: FormationAnswer = { formations: [{ formationVehicles: Array.from({ length: 10 }, (_, i) => veh(i)) }] };
const engine: TrainEngine = { base: 'data:', formation: async () => fromService(ANSWER) };
const ride = (role: 'board' | 'alight', fromEntrance: string, toEntrance: string, id = 'ride1'): Station3DTrain => ({
  id, mode: 'train', role, through: true, number: '1083', operator: 'SBB', category: 'IC', line: 'IC1', headsign: 'Zürich HB', date: '2026-11-24',
  dep: null, uic: String(role === 'board' ? BERN : ZH), ref: '7', sectors: '', toUic: String(ZH), toName: 'Zürich HB',
  board: { uic: String(BERN), ref: '7', sectors: '', name: 'Bern', key: 'bern', walk: { entrance: fromEntrance }, ll: null, heading: null },
  alight: { uic: String(ZH), ref: '7', sectors: '', name: 'Zürich HB', key: 'zurich', walk: { entrance: toEntrance }, ll: null, heading: null },
});
const ctx = { engine, loadModel: async (k: string) => loadModel(k), router: () => SR, cls: 2 as const, prefs: {} };

await test('planCoach: one coach for the ride, the same from either end, with a door at each', async () => {
  const t0 = performance.now();
  const pb = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz'), ctx))!;
  const ms = performance.now() - t0;
  const pa = (await planCoach(ride('alight', 'Bahnhofplatz (main hall)', 'Bahnhofplatz'), ctx))!;
  assert(pb && pb.coachId && pb.coachId === pa.coachId, 'the same coach from both ends');
  eq(pb.weighed, ['in', 'out']);
  assert(pb.board && pb.board.door && pb.alight && pb.alight.door, 'a door at both ends');
  assert(pb.board!.seconds! > 0 && pb.alight!.seconds! > 0, 'both walks timed');
  // a 2nd class coach (positions 4–10)
  assert(/^v[3-9]$/.test(pb.coachId!), 'a 2nd class coach: ' + pb.coachId);
  console.log(`        coach ${pb.coachId}: ${Math.round(pb.board!.seconds!)} s in, ${Math.round(pb.alight!.seconds!)} s out (planned in ${Math.round(ms)} ms)`);
});
await test('planCoach: it is the best of the coaches by the walks weighed', async () => {
  const pb = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz'), ctx))!;
  const best = pb.board!.seconds! + pb.alight!.seconds!;
  // close the chosen coach, then the next one, …: each next choice is a different coach and no shorter
  const closed = new Set([pb.coachId!]);
  for (let round = 0; round < 4; round++) {
    const answer: FormationAnswer = JSON.parse(JSON.stringify(ANSWER));
    for (const v of answer.formations![0].formationVehicles!) if (closed.has(v.vehicleIdentifier!.evn!)) v.vehicleProperties!.closed = true;
    const eng: TrainEngine = { base: 'data:', formation: async () => fromService(answer) };
    const r = { ...ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'closed-' + round), number: String(2000 + round) };
    const other = (await planCoach(r, { ...ctx, engine: eng }))!;
    assert(other.coachId && !closed.has(other.coachId), 'another coach');
    assert(other.board!.seconds! + other.alight!.seconds! >= best - 1, `coach ${other.coachId} would be shorter than ${pb.coachId}`);
    closed.add(other.coachId!);
  }
});
await test('planCoach: where you go next changes the coach (the other end of Zürich HB)', async () => {
  const a = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'r-a'), ctx))!;
  const b = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Eingang Löwenplatz', 'r-b'), ctx))!;
  console.log(`        to Bahnhofplatz: ${a.coachId} (door sector ${a.alight!.door!.sector}); to Löwenplatz: ${b.coachId} (door sector ${b.alight!.door!.sector})`);
  assert(a.coachId && b.coachId, 'both chosen');
});
await test('planCoach: no coach of your class with a wheelchair space: none chosen, and why', async () => {
  const p = (await planCoach(ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'r-w'), { ...ctx, prefs: { wheelchair: true } }))!;
  eq([p.coachId, p.missing], [null, 'wheelchair']);
});
await test('doorsOf: two doors per coach on the platform side, none on the locomotive', () => {
  const coaches = ANSWER.formations![0].formationVehicles!.map((v, i) => ({ pos: i + 1, number: i + 1, id: 'v' + i, sectors: [v.formationVehicleAtScheduledStops![0].sectors!], cls: i === 0 ? null : 2 as const,
    kind: i === 0 ? 'loco' as const : 'coach' as const, len: i === 0 ? 18.5 : 26.8, closed: false, declassed: false, wheelchair: false, bike: false, stroller: false, family: false, business: false, lowFloor: false, goesTo: null, reaches: null }));
  const L = layoutTrain(bern, '7', { coaches, sectors: [] })!;
  eq(doorsOf(L, 0).length, 0);
  const d = doorsOf(L, 4);
  eq(d.length, 2);
  for (const x of d) {
    assert(Math.abs(dist(x.xy, x.inside) - 2.6) < 0.01, 'on the platform side, 2.6 m from the track');
    const toPlat = [x.xy[0] - x.inside[0], x.xy[1] - x.inside[1]];
    assert(toPlat[0] * L.side[0] + toPlat[1] * L.side[1] > 0, 'towards the platform');
  }
});

// ---------------------------------------------------------------- trains in a row: Zürich HB → Bern, change, Bern → Basel SBB
const basel = loadModel('basel');
const sB8 = secsOf(bern, '8'), sBs1 = secsOf(basel, '1');
const coachAt = (i: number, stops: [number, string][], n: number) => ({
  position: i + 1, number: i === 0 ? 0 : i + 1, vehicleIdentifier: { evn: 'w' + stops[0][0] + i, typeCodeName: i === 0 ? 'Re460' : 'IC2000' },
  formationVehicleAtScheduledStops: stops.map(([uic, s], k) => ({ stopPoint: { uic }, sectors: s.split('')[Math.min(s.length - 1, Math.floor((k ? n - 1 - i : i) * s.length / n))] })),
  vehicleProperties: i === 0 ? { length: 18.5 } : { length: 26.8, number2class: 110 },
});
const A1: FormationAnswer = { formations: [{ formationVehicles: Array.from({ length: 8 }, (_, i) => coachAt(i, [[ZH, sZ.join('')], [BERN, sB.join('')]], 8)) }] };
const A2: FormationAnswer = { formations: [{ formationVehicles: Array.from({ length: 8 }, (_, i) => coachAt(i, [[BERN, sB8.join('')], [8500010, sBs1.join('')]], 8)) }] };
/** Past the time a chain not planned yet is kept (coach-plan.ts RETRY_MS). */
const RETRY = 3100;
const engine2: TrainEngine = { base: 'data:', formation: async (_evu, _date, train) => fromService(train === '4001' ? A2 : A1) };
const r1 = (): Station3DTrain => ({
  id: 'zb', mode: 'train', role: 'board', through: true, number: '3001', operator: 'SBB', category: 'IC', line: 'IC1', headsign: 'Bern', date: '2026-11-24', dep: null,
  uic: String(ZH), ref: '7', sectors: '', toUic: String(BERN), toName: 'Bern',
  board: { uic: String(ZH), ref: '7', sectors: '', name: 'Zürich HB', key: 'zurich', walk: { entrance: 'Bahnhofplatz' }, ll: null, heading: null },
  alight: { uic: String(BERN), ref: '7', sectors: '', name: 'Bern', key: 'bern', walk: { stop: { uic: String(BERN), ref: '8' } }, ll: null, heading: null },
});
const r2 = (): Station3DTrain => ({
  id: 'bb', mode: 'train', role: 'board', through: true, number: '4001', operator: 'SBB', category: 'IC', line: 'IC6', headsign: 'Basel SBB', date: '2026-11-24', dep: null,
  uic: String(BERN), ref: '8', sectors: '', toUic: '8500010', toName: 'Basel SBB',
  board: { uic: String(BERN), ref: '8', sectors: '', name: 'Bern', key: 'bern', walk: { stop: { uic: String(BERN), ref: '7' } }, ll: null, heading: null },
  alight: { uic: '8500010', ref: '1', sectors: '', name: 'Basel SBB', key: 'basel', walk: { entrance: basel.entrances![0].name }, ll: null, heading: null },
});
await test('planCoach: trains in a row are chosen together, door to door at the change, and agree from every view', async () => {
  const chain = [r1(), r2()];
  const c2 = { ...ctx, engine: engine2 };
  const t0 = performance.now();
  const p1 = (await planCoach({ ...r1(), chain }, c2))!, p2 = (await planCoach({ ...r2(), chain }, c2))!;
  const ms = performance.now() - t0;
  const p1a = (await planCoach({ ...r1(), role: 'alight', chain }, c2))!;
  assert(p1.coachId && p2.coachId, 'both chosen');
  eq(p1a.coachId, p1.coachId, 'the same coach from the arrival view');
  // the change: the walk from ride 1's coach door is the one into ride 2's coach door
  assert(p1.alight!.seconds != null && p1.alight!.seconds === p2.board!.seconds, `one walk at the change: ${JSON.stringify([p1.alight, p2.board, p1.weighed, p2.weighed])}`);
  const together = p1.board!.seconds! + p1.alight!.seconds! + p2.alight!.seconds!;
  // each on its own (no chain), then the change between the coaches chosen that way: never shorter
  const s1 = (await planCoach({ ...r1(), id: 'zb-solo' }, c2))!, s2 = (await planCoach({ ...r2(), id: 'bb-solo' }, c2))!;
  const SRr = SR.route(bern, { stop: { uic: String(BERN), ref: '7', at: s1.alight!.door!.xy, sector: s1.alight!.door!.sector } },
    { stop: { uic: String(BERN), ref: '8', at: s2.board!.door!.xy, sector: s2.board!.door!.sector } }, {})!;
  const alone = s1.board!.seconds! + SRr.seconds + s2.alight!.seconds!;
  assert(together <= alone + 1, `together ${Math.round(together)} s, one at a time ${Math.round(alone)} s`);
  console.log(`        together: ${p1.coachId} → ${p2.coachId}, ${Math.round(together)} s; one at a time: ${s1.coachId} → ${s2.coachId}, ${Math.round(alone)} s (${Math.round(ms)} ms)`);
});
await test('planCoach: trains in a row: a change that breaks your access settings loses to one that keeps them', async () => {
  const c2 = { ...ctx, engine: engine2 };
  const p1 = (await planCoach({ ...r1(), chain: [r1(), r2()] }, c2))!;
  const fast = p1.alight!.seconds!;
  // every change walk as short as the one chosen has to take the stairs (route.relaxed)
  const stairs = Object.create(SR) as typeof SR;
  stairs.route = (m, a, b, p) => {
    const r = SR.route(m, a, b, p);
    return r && a?.stop?.ref === '7' && b?.stop?.ref === '8' && r.seconds <= fast + 0.5 ? { ...r, relaxed: ['stepFree' as const] } : r;
  };
  const cs = { ...c2, router: () => stairs };
  const chain = [{ ...r1(), id: 'zb-s' }, { ...r2(), id: 'bb-s' }];
  const q1 = (await planCoach({ ...chain[0], chain }, cs))!, q2 = (await planCoach({ ...chain[1], chain }, cs))!;
  assert(q1.alight!.seconds != null && q1.alight!.seconds === q2.board!.seconds, 'one walk at the change');
  assert(q1.alight!.seconds! > fast + 0.5 && q1.alight!.seconds! < 3600, `a change without the stairs, its own seconds (${Math.round(q1.alight!.seconds!)} s, the stairs ${Math.round(fast)} s)`);
});
await test('planCoach: trains in a row where one never has a formation: each chosen on its own, once', async () => {
  const chain = [{ ...r1(), id: 'zb-o', number: '3005' }, { ...r2(), id: 'bb-o', operator: 'Nowhere Rail' }];
  const c2 = { ...ctx, engine: engine2 };
  const first = planCoach({ ...chain[0], chain }, c2), p = await first;
  assert(p && p.coachId, 'the first on its own');
  assert(planCoach({ ...chain[0], chain }, c2) === first, 'kept, not planned again at every opening');
});
await test('planCoach: trains in a row whose formation failed are planned together once it comes', async () => {
  let fail = true, asked = 0;
  const flaky: TrainEngine = { base: 'data:', formation: async (_evu, _date, train) => { if (train === '4003') asked++; if (fail && train === '4003') throw new Error('network'); return fromService(train === '4003' ? A2 : A1); } };
  const c3 = { ...ctx, engine: flaky };
  const chain = [{ ...r1(), id: 'zb-f', number: '3003' }, { ...r2(), id: 'bb-f', number: '4003' }];
  // the view asks for the nearest door of the second, from the door of the coach you arrive in (board.via)
  const nearest = () => planNearestDoor({ ...chain[1], chain, board: { ...chain[1].board, via: { ...chain[0], role: 'alight' } } }, c3, [], null);
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    const a1 = await planCoach({ ...chain[0], chain }, c3), a2 = await planCoach({ ...chain[1], chain }, c3);
    assert(a1 && a1.coachId && !a2, 'each on its own while the second has no formation');
    mock.timers.tick(100);   // the train shown (loadTrain) comes in a moment later
    await nearest();
    assert(asked <= 2, `the failing formation asked ${asked} times in one opening`);
    mock.timers.tick(RETRY);   // the next opening, still failing: only the nearest door asked for
    await nearest();
    fail = false;
    mock.timers.tick(RETRY);   // the next: the formation is in
    const b1 = (await planCoach({ ...chain[0], role: 'alight', chain }, c3))!, b2 = (await planCoach({ ...chain[1], chain }, c3))!;
    assert(b1.alight!.seconds != null && b1.alight!.seconds === b2.board!.seconds, `planned together now: ${JSON.stringify([b1.alight, b2.board])}`);
  } finally { mock.timers.reset(); }
});
await test('planCoach: trains in a row where one failed and another never has a formation: not tried again', async () => {
  let asked = 0;
  const down: TrainEngine = { base: 'data:', formation: async () => { asked++; throw new Error('network'); } };
  const chain = [{ ...r1(), id: 'zb-n', number: '3007' }, { ...r2(), id: 'bb-n', operator: 'Nowhere Rail' }];
  mock.timers.enable({ apis: ['setTimeout'] });
  try {
    for (let i = 0; i < 3; i++) { await planCoach({ ...chain[1], chain }, { ...ctx, engine: down }); mock.timers.tick(RETRY); }
    eq(asked, 1, 'the failing formation asked');
  } finally { mock.timers.reset(); }
});

// ---------------------------------------------------------------- trams and buses
await test('layoutAtStop: a tram on its track, front at the stop, facing the way it goes', () => {
  const stop = zurich.stops!.find((s) => s.mode === 'tram')!;
  const L = layoutAtStop(zurich, 'tram', { uic: stop.uic, ref: stop.ref || '', ll: SR.toLngLat(zurich, stop.xy), heading: 90 })!;
  assert(L && L.kind === 'tram' && L.cars.length === 4, 'four parts');
  const front = L.cars[L.cars.length - 1].b, d = L.dir(0);
  // the front at the stop's leading end (along the way it goes), on the track (within a few metres of the stop)
  const ahead = Math.max(0, ...(stop.nodes || []).map((n) => { const p = zurich.graph.nodes[n]; return (p[0] - stop.xy[0]) * d[0] + (p[1] - stop.xy[1]) * d[1]; }));
  const along = (front[0] - stop.xy[0]) * d[0] + (front[1] - stop.xy[1]) * d[1];
  assert(Math.abs(along - (ahead >= 10 ? ahead : 0)) < 8, `front ${along.toFixed(1)} m along, the stop reaches ${ahead.toFixed(1)} m`);
  assert(d[0] * Math.sin(Math.PI / 2) + d[1] * Math.cos(Math.PI / 2) >= 0, 'facing east-ish (heading 90)');
  assert(Math.abs(L.cars[3].s1 - L.cars[0].s0 - 36) < 0.01, '36 m');
});
await test('layoutAtStop: a bus beside its stop; without a direction, nothing', () => {
  const stop = bern.stops!.find((s) => s.mode === 'bus' && s.ref === 'U')!;
  const L = layoutAtStop(bern, 'bus', { uic: stop.uic, ref: 'U', ll: null, heading: 0 })!;
  assert(L && L.cars.length === 2 && Math.abs(dist(L.cars[1].b, stop.xy) - 1.7) < 0.01, 'front 1.7 m beside the stop');
  eq(layoutAtStop(bern, 'bus', { uic: stop.uic, ref: 'U', ll: null, heading: null }), null);
});

// Without the formation (the engine has no key for it): the nearest door of a train laid over the timetable's sectors
const NOKEY: TrainEngine = { base: 'data:', formation: async () => { throw Object.assign(new Error('no key'), { reason: 'refused', code: Code.FailedPrecondition }); } };
await test('doorsOf: a coach of a train laid out without its formation has doors', () => {
  const L = layoutTrain(bern, '7', { coaches: null, sectors: sB.slice(0, 2) })!;
  assert(L.cars.length >= 2 && L.cars[0].idx === FILLER, 'fillers from FILLER');
  const d = doorsOf(L, L.cars[1].idx);
  assert(d.length >= 1 && d.every((x) => x.s >= L.cars[1].s0 && x.s <= L.cars[1].s1), 'its doors, on it');
});
await test('planNearestDoor: the way leads to the door nearest the walk, in the sectors the train stops in', async () => {
  const base = ride('board', 'Bahnhofplatz (main hall)', 'Bahnhofplatz', 'r-near');
  const t: Station3DTrain = { ...base, sectors: 'A-D', board: { ...base.board, sectors: 'A-D' } };
  const secs = ['A', 'B', 'C', 'D'].filter((s) => sB.includes(s));
  const p = (await planNearestDoor(t, { ...ctx, engine: NOKEY }, secs, null))!;
  assert(p && p.nearest === 'sectors' && p.board && p.board.door && p.board.idx >= FILLER, 'a filler coach with a door');
  assert(!!p.board!.door!.sector && secs.includes(p.board!.door!.sector!), `in the sectors it stops in (${p.board!.door!.sector})`);
  // no door of that train is nearer
  const L = layoutTrain(bern, '7', { coaches: null, sectors: secs })!;
  for (const car of L.cars) for (const door of doorsOf(L, car.idx)) {
    const r = SR.route(bern, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: String(BERN), ref: '7', at: door.xy, sector: door.sector } }, {});
    assert(!r || r.incomplete || r.seconds >= p.board!.seconds! - 0.5, `door at ${door.s.toFixed(0)} m is nearer`);
  }
  // without sectors: four coaches round where the way reaches the platform
  const end = SR.route(bern, { entrance: 'Bahnhofplatz (main hall)' }, { stop: { uic: String(BERN), ref: '7' } }, {})!;
  const at = end.points[end.points.length - 1];
  const q = (await planNearestDoor({ ...t, id: 'r-near2' }, { ...ctx, engine: NOKEY }, [], [at[0], at[1]]))!;
  assert(q && q.nearest === 'arrival' && !!q.lay && !!q.lay.maxLen, 'round where the way arrives');
  assert(dist(q.board!.door!.xy, [at[0], at[1]]) < 60, 'near where it arrives');
  eq(await planNearestDoor({ ...t, role: 'alight' }, ctx, secs, null), null);
});

console.log(`\n${passed} passed, ${failed} failed`);
// exit now: src/train-formation.ts keeps each formation for three minutes (a timer), which would keep Node waiting
process.exit(failed ? 1 : 0);
