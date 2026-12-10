// Tests for the glass stations' parts of the station models (scripts/pack-station-ghosts.mts, which the build publishes
// a file a station as station-ghosts-<hash>/<key>.json): every station with a hand-made model is there, with
// the same parts the tilted map took from the model itself before (src/station-ghost-parts.ts), and the same models
// always give the same file. Offline; exit code 1 on any failure.
//
//   node tools/test_station_ghosts.mts
import fs from 'node:fs';
import vm from 'node:vm';
import { isDeepStrictEqual } from 'node:util';
import { stationGhosts, stationModelKeys } from '../scripts/build.mts';
import type { GhostParts } from '../src/station-ghost-parts.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const file = stationGhosts();
const all = JSON.parse(file.toString('utf8')) as Record<string, GhostParts>;
const keys = stationModelKeys();
check(keys.length > 5 && keys.includes('bern') && keys.includes('zurich'), `the stations with a model (${keys.length})`);
check(isDeepStrictEqual(Object.keys(all).sort(), keys), 'all of them in the file, and no other');
// the models run in this realm (their arrays are this realm's), so the parts compare as they are: a typed array, -0 or
// NaN in a model would not come through JSON the same, and is caught
const g = globalThis as { window?: { STATION3D?: Record<string, StationModel> } };
g.window = {};
let differ = 0;
for (const key of keys) {
  vm.runInThisContext(fs.readFileSync(new URL(`../stations3d/${key}.js`, import.meta.url), 'utf8'));
  const m = g.window.STATION3D![key];
  // as src/app/station-ghost.ts took them from the model before
  const before = { shellMesh: m.shellMesh ?? [], floors: m.areas.filter((a) => a.level >= 0 && (a.kind === 'platform' || a.kind === 'floor')).map((a) => a.ring) };
  if (!isDeepStrictEqual(all[key], before)) { differ++; console.log('   ', key); }
}
check(!differ, `each station's roofs and floors as in its model (${differ} differ)`);
check(all.bern.shellMesh.length > 0 && all.bern.floors.length > 0, "Bern's real roofs and its floors are there");
check(stationGhosts().equals(file), 'the same models give the same file');
// Guard against a single model or the collection growing out of measure: the page fetches each station's own file
// (Bern's 67 kB with its hand-picked roofs, the next largest ~8 kB, median ~0.6 kB; each added hub adds ~1–5 kB).
const perStation = Object.entries(all).map(([k, v]) => [k, Buffer.byteLength(JSON.stringify(v), 'utf8')] as const);
const maxOther = perStation.filter(([k]) => k !== 'bern').reduce((m, e) => (e[1] > m[1] ? e : m), ['', 0] as readonly [string, number]);
const bernBytes = perStation.find(([k]) => k === 'bern')![1];
check(bernBytes < 80_000 && maxOther[1] < 15_000, `per-station bounds (bern ${Math.round(bernBytes / 1024)} kB, max other ${maxOther[0]} ${Math.round(maxOther[1] / 1024)} kB)`);
const totalCap = 90_000 + keys.length * 1_500;
check(file.length < totalCap, `all of them together ${Math.round(file.length / 1024)} kB (< ${Math.round(totalCap / 1024)} kB for ${keys.length} models)`);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
