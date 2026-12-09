// How long the Kante engine takes to answer the calls the app makes, measured from this machine: each call N times
// over one kept-alive connection, after one warm-up. `node tools/perf/kante-latency.mts [url] [runs] [filter]`
// (filter: only the calls whose name has it). The same plan asked again skips the walk searches the engine keeps
// (kante/docs/ARCHITECTURE.md, API): tools/perf/kante-plans.mts times plans asked for the first time.
import type { CallOptions } from '@connectrpc/connect';
import { kanteClient } from '../kante-client.mts';
import { coord } from '../../src/kante-api.ts';

const base = process.argv[2] || 'https://kante.omniroute.app';
const runs = Number(process.argv[3] || 10);
const k = kanteClient(base);
// the moment asked about: now, or `KANTE_BENCH_AT` (an ISO time: an engine whose timetable starts later)
const now = Math.floor((process.env.KANTE_BENCH_AT ? Date.parse(process.env.KANTE_BENCH_AT) : Date.now()) / 1000);
const bern: [number, number] = [7.4391, 46.9490];
const box = { $typeName: 'kante.v1.BBox' as const, southWest: coord([7.40, 46.93]), northEast: coord([7.48, 46.97]) };

// a trip of Bern's departure board, for GetTrip
let trip: Promise<{ tripId: string; serviceDate: string }> | null = null;
const aTrip = () => (trip ??= k.departures({ at: { case: 'station', value: '8507000' }, time: now, limit: 5 }).then((r) => r.departures[0]));

const calls: [string, (o: CallOptions) => Promise<unknown>][] = [
  ['GetMeta', (o) => k.getMeta({}, o)],
  ['Search "bahnhof"', (o) => k.search({ q: 'bahnhof', near: coord(bern), limit: 10 }, o)],
  ['Search "Zürich HB"', (o) => k.search({ q: 'Zürich HB', near: coord(bern), limit: 10 }, o)],
  ['Search "restaurant"', (o) => k.search({ q: 'restaurant', near: coord(bern), limit: 10 }, o)],
  ['Departures Bern', (o) => k.departures({ at: { case: 'station', value: '8507000' }, time: now, limit: 40 }, o)],
  ['GetTrip', async (o) => { const d = await aTrip(); return k.getTrip({ id: d.tripId, date: d.serviceDate, t: now }, o); }],
  ['Vehicles Bern 8 km', (o) => k.vehicles({ bbox: box, t: now }, o)],
  ['Plan Bern → Zürich HB', (o) => k.plan({ start: { case: 'from', value: { pos: coord(bern) } }, to: { pos: coord([8.5402, 47.3782]) }, time: now }, o)],
  ['Plan Bern → Ostermundigen', (o) => k.plan({ start: { case: 'from', value: { pos: coord([7.4474, 46.9479]) } }, to: { pos: coord([7.4876, 46.9563]) }, time: now }, o)],
  ['Plan Lausanne → St. Gallen', (o) => k.plan({ start: { case: 'from', value: { pos: coord([6.6291, 46.5167]) } }, to: { pos: coord([9.3700, 47.4232]) }, time: now }, o)],
];

const pct = (xs: number[], p: number) => xs.slice().sort((a, b) => a - b)[Math.min(xs.length - 1, Math.floor(p * xs.length))];
const only = process.argv[4] || '';
for (const [name, fn] of calls.filter(([n]) => n.includes(only))) {
  const ms: number[] = [];
  const took: number[] = [];
  const server: number[] = [];
  // the server's own time, from its Server-Timing header (an engine from before it has none)
  const o: CallOptions = { onHeader: (h) => { const m = /engine;dur=([\d.]+)/.exec(h.get('server-timing') ?? ''); if (m) server.push(Number(m[1])); } };
  try {
    await fn(o);
    server.length = 0;
    for (let i = 0; i < runs; i++) {
      const t0 = performance.now();
      const r = await fn(o) as { tookMs?: number };
      ms.push(performance.now() - t0);
      if (r && typeof r.tookMs === 'number') took.push(r.tookMs);
    }
    // (a plan says how long its search took, and every answer how long the server took: the rest is the way there
    // and back)
    const engine = took.length ? `  search median ${pct(took, 0.5).toFixed(0).padStart(4)} ms` : '';
    const own = server.length ? `  server median ${pct(server, 0.5).toFixed(0).padStart(4)} ms p90 ${pct(server, 0.9).toFixed(0).padStart(4)} ms` : '';
    console.log(`${name.padEnd(28)} median ${pct(ms, 0.5).toFixed(0).padStart(5)} ms  p90 ${pct(ms, 0.9).toFixed(0).padStart(5)} ms${own}${engine}`);
  } catch (e) {
    console.log(`${name.padEnd(28)} failed: ${(e as Error).message}`);
  }
}
