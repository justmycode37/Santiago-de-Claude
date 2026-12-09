// The station router (src/station-route.ts) on every station model, each from cold: the first route (the model's
// preparation included), then routes between its stops, from stops to entrances and back (wheelchair too, and on a
// day with closures), sector times and why(). Prints the times per model and a hash of all the answers, so a change
// that should not change them can be checked against the code before it (and WARM=1: each model made ready with
// StationRoute.warm() first, as the page does while the engine plans, which must not change them either):
//
//   node tools/perf/station-route-bench.mts [out.json]          (SRC=<path of another station-route.ts> to compare)
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import type { StationRouteEndpoint } from '../../src/station-route.ts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const SR = (await import(process.env.SRC ? path.resolve(process.env.SRC) : '../../src/station-route.ts')).StationRoute as typeof import('../../src/station-route.ts').StationRoute;
const g = globalThis as unknown as { window: typeof globalThis; STATION3D?: Record<string, StationModel> };
g.window = globalThis;
const files = fs.readdirSync(path.join(ROOT, 'stations3d')).filter((f) => f.endsWith('.js') && !f.includes('solid') && !f.startsWith('_') && f !== 'index.js');
const hashes: Record<string, string> = {};
for (const f of files) {
  const before = new Set(Object.keys(g.STATION3D || {}));
  vm.runInThisContext(fs.readFileSync(path.join(ROOT, 'stations3d', f), 'utf8'), { filename: f });
  const key = Object.keys(g.STATION3D || {}).find((k) => !before.has(k));
  if (!key) continue;
  const m = g.STATION3D![key];
  const stops = (m.stops || []).filter((s) => s.ref != null).slice(0, 25);
  const ents = (m.entrances || []).map((e) => e.name).filter((x) => x != null).slice(0, 6);
  const stop = (s: StationStop): StationRouteEndpoint => ({ stop: { uic: s.uic, ref: s.ref } });
  const answers: unknown[] = [], times: number[] = [];
  if (process.env.WARM) SR.warm(m, { date: '2026-12-10' });
  const go = (a: StationRouteEndpoint, b: StationRouteEndpoint, prefs: Parameters<typeof SR.route>[3]) => {
    const t = performance.now();
    answers.push(SR.route(m, a, b, prefs));
    times.push(performance.now() - t);
  };
  for (let i = 0; i < stops.length; i++) for (let j = 0; j < stops.length; j += 3) if (i !== j) go(stop(stops[i]), stop(stops[j]), { date: '2026-12-10' });
  for (const s of stops.slice(0, 10)) for (const e of ents.slice(0, 3)) {
    answers.push(SR.sectorTimes(m, stop(s), { entrance: e }, { date: '2026-12-10' }));
    answers.push(SR.why(m, stop(s), { entrance: e }, { stepFree: true, date: '2026-12-20' }));
  }
  for (const s of stops.slice(0, 8)) for (const e of ents) {
    go(stop(s), { entrance: e }, { date: '2026-12-20' });
    go({ entrance: e }, stop(s), { wheelchair: true, date: '2026-12-10' });
  }
  hashes[key] = crypto.createHash('sha1').update(JSON.stringify(answers)).digest('hex');
  const rest = times.slice(1).reduce((a, b) => a + b, 0);
  console.log(`${key.padEnd(16)} first ${(times[0] ?? 0).toFixed(1).padStart(6)} ms   ${times.length - 1} more ${rest.toFixed(0).padStart(5)} ms   ${hashes[key].slice(0, 12)}`);
}
if (process.argv[2]) fs.writeFileSync(process.argv[2], JSON.stringify(hashes));
