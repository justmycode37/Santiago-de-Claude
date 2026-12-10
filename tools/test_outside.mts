// Tests for "Less outside" (src/outside.ts): a journey's minutes outside, where they are, what a tight change is
// expected to cost, and which journey is shown first. The journeys are made up, in the engine's shapes; offline.
// Exit code 1 on any failure.
//
//   node tools/test_outside.mts
import { create } from '@bufbuild/protobuf';
import {
  CoverKind, Mode, WalkKind, pathOf, type RideLeg, type Walk,
} from '../src/kante-api.ts';
import {
  FloorSchema, LineSchema, QuaySchema, RideLegSchema, StopCallSchema, WalkSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import fs from 'node:fs';
import vm from 'node:vm';
import { outside, outsideOf, pickLessOutside, setShelter, shelterOf } from '../src/outside.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const near = (a: number, b: number, tol = 1) => Math.abs(a - b) <= tol;

const T = 1_800_000_000; // a unix time
// a walk east from x0 (degrees) of n equal stretches, each `cover`ed as given ('' open), on floors `lv`
function walk(dep: number, secs: number, covers: string[], lv?: number[]): Walk & { type: 'walk' } {
  const pts = covers.length + 1, geometry = pathOf(Array.from({ length: pts }, (_, i) => [8.5 + i * 0.001, 47.37]));
  const covered = covers.map((c, i) => ({ c, i })).filter((x) => x.c)
    .map((x) => ({ kind: ({ arcade: CoverKind.ARCADE, passage: CoverKind.PASSAGE, underpass: CoverKind.UNDERPASS, indoors: CoverKind.INDOORS } as Record<string, CoverKind>)[x.c], from: x.i, to: x.i + 1 }));
  const w = create(WalkSchema, { kind: WalkKind.TRANSFER, dep, arr: dep + secs, durationS: secs, distanceM: 75 * covers.length, geometry, covered,
    levels: lv ? lv.map((level) => create(FloorSchema, { level })) : [] });
  return Object.assign(w, { type: 'walk' as const });
}
// a ride boarded at `quay` (a SLOID) at dep, the vehicle there from vArr, off at arr
function ride(quay: string, dep: number, arr: number, mode = Mode.TRAM, vArr?: number) {
  const from = create(StopCallSchema, { quay: create(QuaySchema, { id: `ch:1:sloid:${quay}` }), dep, aimedDep: dep, ...(vArr != null ? { arr: vArr, aimedArr: vArr } : {}) });
  const to = create(StopCallSchema, { quay: create(QuaySchema, { id: 'ch:1:sloid:9999:0:1' }), arr, aimedArr: arr });
  const leg: RideLeg = create(RideLegSchema, { from, to, line: create(LineSchema, { mode, category: mode === Mode.TRAM ? 'T' : 'S', name: '4' }) });
  return { type: 'ride' as const, legs: [leg], from, to };
}
type P = ReturnType<typeof walk> | ReturnType<typeof ride>;
const ends = (p: P) => (p.type === 'walk' ? [p.dep, p.arr] : [p.from.dep!, p.to.arr!]);
const journey = (parts: P[]) => ({ dep: ends(parts[0])[0], arr: ends(parts[parts.length - 1])[1], parts });

setShelter({ '1000:0:1': ['roof', null], '2000:0:1': ['roof', 60], '3000:0:1': ['under', null], '4000:0:1': ['open', null] });

console.log('walks');
{
  const o = outsideOf(journey([walk(T, 400, ['', '', 'indoors', 'indoors'])]));
  check(near(o.secs, 200), `half of a walk indoors: 200 s outside (${o.secs.toFixed(0)})`);
  const u = outsideOf(journey([walk(T, 300, ['', '', ''], [0, 0, 0, -1])]));
  check(near(u.secs, 200), `the stretch below the street is not outside (${u.secs.toFixed(0)})`);
  check(near(u.cost, 200 + 0.25 * 100), `underground weighs a quarter (${u.cost.toFixed(0)})`);
  const a = outsideOf(journey([walk(T, 200, ['arcade', ''])]));
  check(near(a.secs, 200) && near(a.cost, 150), `an arcade is outside, at half weight (${a.secs.toFixed(0)} s, ${a.cost.toFixed(0)})`);
  check(a.spans.length === 2 && a.spans[0].cover === 'roof' && a.spans[1].cover === 'open', 'its spans in order: roof, open');
}

console.log('waits');
{
  // walk 120 s to a roofed stop, wait 180 s, ride
  const j = journey([walk(T, 120, ['']), ride('1000:0:1', T + 300, T + 900)]);
  const o = outsideOf(j);
  check(near(o.secs, 300), `walk and wait outside: 300 s (${o.secs.toFixed(0)})`);
  check(o.waits.length === 1 && o.waits[0].cover === 'roof' && near(o.waits[0].secs, 180), 'the wait is 180 s under a roof');
  // the tram already stands at the stop for the last 100 s
  const v = outsideOf(journey([walk(T, 120, ['']), ride('1000:0:1', T + 300, T + 900, Mode.TRAM, T + 200)]));
  check(near(v.waits[0].secs, 80), `waited in the standing vehicle is not outside (${v.waits[0].secs.toFixed(0)} s at the stop)`);
  // an unknown stop counts as open
  const u = outsideOf(journey([walk(T, 60, ['']), ride('5555:0:1', T + 240, T + 600)]));
  check(u.waits[0].cover === 'open' && near(u.cost, 240), 'a stop not in the data is open');
}

console.log('an indoor space near the stop');
{
  // 600 s to wait at a stop with an indoor space 60 s away: 60 there, 420 inside, 60 back, 60 at the stop
  const o = outsideOf(journey([walk(T, 60, ['']), ride('2000:0:1', T + 660, T + 900)]));
  check(o.waits[0].refuge === true, 'the wait is long enough to spend inside');
  check(near(o.secs, 60 + 60 + 60 + 60), `outside: the walk, there and back, and a minute at the stop (${o.secs.toFixed(0)})`);
  check(o.spans.some((s) => s.cover === 'indoor' && near(s.t1 - s.t0, 420)), '420 s indoors');
  const short = outsideOf(journey([walk(T, 60, ['']), ride('2000:0:1', T + 200, T + 900)]));
  check(short.waits[0].refuge === false, 'a short wait stays at the stop');
}

console.log('changes');
{
  // tram, then a change walk of 60 s, then a tram that leaves as you get there (0 s to spare)
  const tight = outsideOf(journey([ride('1000:0:1', T, T + 600), walk(T + 600, 60, ['']), ride('4000:0:1', T + 660, T + 1200)]));
  check(near(tight.riskS, 0.49 * 450), `a change with no time to spare: half a tram's headway expected (${tight.riskS.toFixed(0)} s)`);
  check(near(tight.riskCost, 0.49 * 450), 'waited at an open stop');
  const easy = outsideOf(journey([ride('1000:0:1', T, T + 600), walk(T + 600, 60, ['']), ride('3000:0:1', T + 960, T + 1200)]));
  check(near(easy.riskS, 0.06 * 450), `five minutes to spare: little expected (${easy.riskS.toFixed(0)} s)`);
  check(near(easy.riskCost, 0.06 * 450 * 0.25), 'waited underground');
  const train = outsideOf(journey([ride('1000:0:1', T, T + 600, Mode.RAIL), walk(T + 600, 60, ['']), ride('4000:0:1', T + 660, T + 1200, Mode.RAIL)]));
  check(near(train.riskS, 0.49 * 900), 'an S-Bahn: a quarter hour');
}

console.log('the journey shown first');
{
  const fastest = journey([walk(T, 600, ['', '']), ride('4000:0:1', T + 600, T + 1200)]); // 10 min walk, arrives T+1200
  const closer = journey([walk(T + 60, 120, ['']), ride('1000:0:1', T + 180, T + 1380)]); // 2 min walk, 3 min later
  const late = journey([walk(T + 60, 60, ['']), ride('1000:0:1', T + 120, T + 2000)]); // 1 min walk, 13 min later
  check(pickLessOutside([fastest, closer, late], fastest) === closer, 'the one 3 min later with 8 min less outside');
  check(pickLessOutside([fastest, late], fastest) === fastest, 'not one more than 10 min later');
  // the same minutes outside, one with a change that leaves nothing to spare
  const risky = journey([walk(T + 60, 60, ['']), ride('1000:0:1', T + 120, T + 600), walk(T + 600, 60, ['']), ride('4000:0:1', T + 660, T + 1300)]);
  const safe = journey([walk(T + 60, 60, ['']), ride('1000:0:1', T + 120, T + 600), walk(T + 600, 60, ['']), ride('3000:0:1', T + 840, T + 1360)]);
  check(pickLessOutside([fastest, risky, safe], fastest) === safe, 'the change that holds over the one that may not, a minute later');
  // arrive by: the one that leaves last is the quickest; leaving 3 min earlier for 8 min less outside
  const a1 = journey([walk(T + 300, 600, ['', '']), ride('4000:0:1', T + 900, T + 1500)]);
  const a2 = journey([walk(T + 120, 120, ['']), ride('1000:0:1', T + 240, T + 1500)]);
  check(pickLessOutside([a1, a2], a1, true) === a2, 'arriving by a time: leaving a little earlier for less outside');
}

console.log('shelter.js');
{
  const q = shelterOf('10 0:1751r43,i,1:1o42;5 A:1:2u;8500000 r');
  check(q.size === 5, 'every boarding point of the text');
  check(String(q.get('10:0:1751')) === 'roof,43' && String(q.get('10')) === 'indoor,' && String(q.get('10:1:1')) === 'open,42', 'a stop, its own point and its seconds');
  check(String(q.get('15:A:1:2')) === 'under,' && String(q.get('8500015')) === 'roof,', 'stops as steps from the one before');
  check(shelterOf('').size === 0, 'empty: none');
  check(String(shelterOf('7 0:1x30,y').get('7:0:1')) === 'open,30' && String(shelterOf('7 y').get('7')) === 'open,', 'a class it does not know: open, with its seconds');
  const page = { window: {} as { SHELTER_DATA?: { s: string } } };
  vm.runInNewContext(fs.readFileSync(new URL('../shelter.js', import.meta.url), 'utf8'), page);
  const all = shelterOf(page.window.SHELTER_DATA!.s);
  const points = page.window.SHELTER_DATA!.s.split(';').reduce((n, line) => n + line.split(',').length, 0);
  check(all.size === points && all.size > 15000, `the repository's shelter.js: every boarding point read (${all.size})`);
}

console.log('a journey worked out before the shelter data came is worked out again (known bugs M2)');
{
  // a long wait at a stop the data has not come for yet: open, all of it outside; with the data, a waiting room near it
  const j = journey([walk(T, 120, ['']), ride('5000:0:1', T + 3720, T + 4500)]);
  const before = outside(j);
  check(near(before.secs, 3720), `before: every stop open, the whole wait outside (${before.secs.toFixed(0)} s)`);
  check(outside(j) === before, 'kept while nothing has changed');
  setShelter({ '5000:0:1': ['roof', 90] });
  const after = outside(j);
  check(after !== before && after.secs < 600, `the data in: the wait spent in the waiting room (${after.secs.toFixed(0)} s outside)`);
  check(after.waits[0].cover === 'roof' && after.waits[0].refuge, 'the stop has a roof, and the wait is waited indoors');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
