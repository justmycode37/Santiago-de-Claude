// The pages of journeys as the app asks for them (KanteJourney.plans() and more() in src/engine-journey.ts, as
// they are), with the engine stubbed: a journey the engine adds to the first page (the one that arrives first,
// kante/engine/crates/server/src/plan.rs, page()) and returns again on the earlier page is shown once, and the
// earlier page adds what it has. With "Less outside" on, a saved or reloaded journey is also looked for among the
// second request's answers. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_pages.mts
import { mock } from 'node:test';
import { create } from '@bufbuild/protobuf';
import { Mode } from '../src/kante-api.ts';
import { JourneySchema, PlanResponseSchema } from '../src/gen/kante/v1/engine_pb.js';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const SRC = new URL('../src/', import.meta.url);
// The module's exports go in as `exports` from Node 24.15 and 25.9 on, as `namedExports` before
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, SRC).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);

// A journey of the engine: one ride from A to B, leaving and arriving at these times (unix seconds), with changes
const D = 1795503600; // Tue 24 Nov 2026 08:00 in Zürich
const journey = (dep: number, arr: number, transfers: number, trip = `t${dep}`) => create(JourneySchema, {
  id: `${dep}-${arr}-${transfers}`, dep, arr, durationS: arr - dep, transfers, walkS: 0, walkM: 0,
  legs: [{ kind: { case: 'ride', value: { line: { name: 'S1', mode: Mode.RAIL }, headsign: 'B', tripId: trip, serviceDate: '2026-11-24',
    from: { quay: { stationName: 'A' }, dep, seq: 1 }, to: { quay: { stationName: 'B' }, arr, seq: 2 } } } }],
});
const tripOf = (j: ReturnType<typeof journey>) => (j.legs[0].kind.case === 'ride' ? j.legs[0].kind.value.tripId : '');
// leaving at 07:50: 08:00–11:00 with two changes (arrives first), 08:00:30–11:30 with one, 10:30–11:45 direct
const X = journey(D, D + 3 * 3600, 2), Y = journey(D + 30, D + 3.5 * 3600, 1), Z = journey(D + 2.5 * 3600, D + 3.75 * 3600, 0);
// what the engine answers: main's pages (from the direct one, ±60 s) and on the first page also the one arriving first
const page = (journeys: ReturnType<typeof journey>[], earlier: string, later: string) => create(PlanResponseSchema, { journeys, earlier, later });
let pages: Record<string, object> = {
  first: page([X, Z], `e:${Z.dep - 60}`, `l:${Z.dep + 60}`),
  [`e:${Z.dep - 60}`]: page([X, Y], `e:${X.dep - 60}`, `l:${Y.dep + 60}`),
};
const asked: string[] = [];
// (the second request of "Less outside", with a walk of at most 8 minutes: its own page)
fake('engine.ts', { KANTE: { plan: async (body: { page?: string; options: { maxWalkMin: number } }) => {
  const key = body.options.maxWalkMin === 8 ? 'closer' : body.page || 'first';
  asked.push(key);
  return pages[key];
}, failure: () => 'down', available: () => true } });
let lessOutside = false;
fake('settings.ts', { SETTINGS: { prefs: () => ({ walkKmh: 4.7, extraChangeMin: 0, maxWalkMin: 20, modes: [], lessOutside }), transportations: () => [] } });
// (what is over each stop is the page's: none here, so nothing outside counts)
fake('outside.ts', { loadShelter: async () => {}, outside: () => ({ cost: 0 }), pickLessOutside: (_: unknown, best: unknown) => best });

const { KanteJourney, ridesOf } = await import(new URL('engine-journey.ts', SRC).href);
const o = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null);
const ids = (list: { id: string }[]) => list.map((j) => j.id);
console.log('first page');
check(JSON.stringify(ids(o.list)) === JSON.stringify([X.id, Z.id]), `the direct one and the one arriving first: ${ids(o.list)}`);
check(o.earlier && o.later, 'both directions offered');
console.log('earlier');
await KanteJourney.more(o, 'earlier');
check(asked[1] === `e:${Z.dep - 60}`, `asked with main's cursor: ${asked[1]}`);
check(JSON.stringify(ids(o.list)) === JSON.stringify([X.id, Y.id, Z.id]), `the one returned again is shown once, the other added: ${ids(o.list)}`);


// A live update between the pages: the added journey leaves and arrives 30 s later when Earlier returns it, so its
// id is another; it makes the same rides, so it replaces the one in the list. (A second direct one at 10:45.)
console.log('earlier, after a live delay of the journey added back');
const Z2 = journey(D + 2.75 * 3600, D + 4 * 3600, 0);
const X2 = journey(X.dep + 30, X.arr + 30, 2, tripOf(X));
pages = {
  first: page([X, Z, Z2], `e:${Z.dep - 60}`, `l:${Z2.dep + 60}`),
  [`e:${Z.dep - 60}`]: page([X2, Y], `e:${X2.dep - 60}`, `l:${Y.dep + 60}`),
};
const o2 = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null);
await KanteJourney.more(o2, 'earlier');
const rows = o2.list.map((j: { dep: number; arr: number }) => `${j.dep - D}-${j.arr - D}`);
check(JSON.stringify(ids(o2.list)) === JSON.stringify([X2.id, Y.id, Z.id, Z2.id]), `the delayed one replaces it, shown once: ${rows}`);
check(!o2.list.some((j: { id: string }) => j.id === X.id), 'the one before the delay is gone');

console.log('"Less outside": a saved journey found among the second request\'s answers');
lessOutside = true;
const W = journey(D + 600, D + 3.6 * 3600, 1); // one more change margin: not among the quickest
pages = { first: page([X, Z], '', ''), closer: page([W], '', '') };
asked.length = 0;
const o3 = await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null, { rides: ridesOf(W) });
check(asked.includes('closer') && o3.shared?.id === W.id, `asked for too, and found: ${asked}`);
asked.length = 0;
await KanteJourney.plans([7.44, 46.95], { lngLat: [7.45, 46.96] }, null, { rides: ridesOf(W), options: { maxWalkMin: 20 } });
check(!asked.includes('closer'), `at a link's sender's pace: not asked (${asked})`);
lessOutside = false;

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
