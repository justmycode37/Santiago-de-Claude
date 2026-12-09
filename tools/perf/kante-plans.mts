// Plans a fixed set of real trips on a Kante engine, the way the app asks (src/engine-journey.ts): each trip once
// (first ask), then its next page of later journeys and the same trip again (asked again). Prints the times and
// writes every answer (its `took_ms` set to 0) to a folder, so two engines' answers can be compared byte for byte.
//
//   node tools/perf/kante-plans.mts <url> <out dir> [ISO time, default 2026-12-14T08:00:00+01:00]
import { create, toBinary } from '@bufbuild/protobuf';
import { mkdirSync, writeFileSync } from 'node:fs';
import { kanteClient } from '../kante-client.mts';
import { coord, Hills, Stairs, type PlanResponse } from '../../src/kante-api.ts';
import { PlanResponseSchema } from '../../src/gen/kante/v1/engine_pb.js';

const [url = 'http://127.0.0.1:8080', out = 'kante-plans', at = '2026-12-14T08:00:00+01:00'] = process.argv.slice(2);
const k = kanteClient(url);
const t = Math.floor(Date.parse(at) / 1000);
mkdirSync(out, { recursive: true });

// [name, from [lon, lat], to [lon, lat], station id of the destination when it is one]
const trips: [string, [number, number], [number, number], string?][] = [
  ['bern-zuerichhb', [7.4391, 46.9490], [8.5402, 47.3782], 'st:Parentch:1:sloid:3000'],
  ['bern-ostermundigen', [7.4474, 46.9479], [7.4876, 46.9563]],
  ['lausanne-stgallen', [6.6291, 46.5167], [9.3700, 47.4232]],
  ['zuerich-oerlikon-wiedikon', [8.5440, 47.4111], [8.5180, 47.3713]],
  ['basel-luzern', [7.5890, 47.5596], [8.3093, 47.0502]],
  ['geneve-cornavin-plainpalais', [6.1423, 46.2102], [6.1416, 46.1985]],
  ['wankdorf-bruennen', [7.4643, 46.9628], [7.3763, 46.9439]],
  ['chur-arosa', [9.5297, 46.8538], [9.6793, 46.7833]],
  ['lugano-bellinzona', [8.9468, 46.0037], [9.0236, 46.1956]],
  ['zermatt-brig', [7.7491, 46.0244], [7.9883, 46.3194]],
];
// the app's default settings (src/settings-store.ts), as src/engine-journey.ts options() sends them
const routing = (stairs: Stairs) => ({ walkSpeed: 1.306, stairs, escalators: true, wheelchair: false, hills: Hills.NORMAL, flatterChanges: true, transferMarginS: 0, maxWalkMin: 20 });

const ms: Record<string, number[]> = { first: [], later: [], again: [], stepfree: [] };
const keep = (name: string, r: PlanResponse) => writeFileSync(`${out}/${name}.bin`, toBinary(PlanResponseSchema, create(PlanResponseSchema, { ...r, tookMs: 0 })));
const timed = async <T,>(what: string, fn: () => Promise<T>) => { const t0 = performance.now(); const r = await fn(); ms[what].push(performance.now() - t0); return r; };
// (a first plan of another trip: a fresh engine sets up each thread's search space at its first plans)
for (let i = 0; i < 3; i++) await k.plan({ start: { case: 'from', value: { pos: coord([7.6300, 46.7550]) } }, to: { pos: coord([7.6810, 46.6870]) }, time: t, options: routing(Stairs.OK) }).catch(() => null);
for (const [name, a, b, id] of trips) {
  const ask = (stairs = Stairs.OK) => ({ start: { case: 'from' as const, value: { pos: coord(a) } }, to: { pos: coord(b), ...(id ? { id } : {}) }, time: t, options: routing(stairs) });
  try {
    const first = await timed('first', () => k.plan(ask()));
    keep(name, first);
    if (first.later) keep(name + '.later', await timed('later', () => k.plan({ ...ask(), page: first.later })));
    keep(name + '.again', await timed('again', () => k.plan(ask())));
    keep(name + '.stepfree', await timed('stepfree', () => k.plan(ask(Stairs.NEVER))));
    console.log(`${name.padEnd(28)} ${ms.first.at(-1)!.toFixed(0).padStart(5)} ms first, ${first.journeys.length} journeys`);
  } catch (e) {
    console.log(`${name.padEnd(28)} failed: ${(e as Error).message}`);
  }
}
const med = (xs: number[]) => xs.slice().sort((x, y) => x - y)[Math.floor(xs.length / 2)] ?? NaN;
const sum = (xs: number[]) => xs.reduce((x, y) => x + y, 0);
for (const [what, xs] of Object.entries(ms)) console.log(`${what.padEnd(9)} median ${med(xs).toFixed(0).padStart(5)} ms  total ${sum(xs).toFixed(0).padStart(6)} ms  (${xs.length})`);
