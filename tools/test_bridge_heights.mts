// Tests for the bridges' real heights' fetching (src/app/bridge-heights.ts): a tile that failed is asked for again
// once its wait is over, with the map still, also when it failed after another (the one timer for all of them, set by
// the first, fires while its wait is still on). The module is imported as it is, with the map and vehicle-3d.ts
// stubbed and the clock faked (node:test's mock.timers). Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_bridge_heights.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const shape = (exports: Record<string, unknown>) => (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1];
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href, shape(exports));
fake('map.ts', { map: { triggerRepaint: () => {} } });
fake('vehicle-3d.ts', { setBridges: () => {} });

// two zoom-12 tiles by Zürich: A fails at first and then comes; B fails 5 s after A, each time
const A = 'bridges/12-2145-1434.json', B = 'bridges/12-2146-1434.json', C = 'bridges/12-2147-1434.json';
const asked = new Map<string, number>();
let failB: (() => void) | null = null;
const g = globalThis as Record<string, unknown>;
g.window = globalThis;
g.fetch = (url: string) => {
  const n = (asked.get(url) ?? 0) + 1;
  asked.set(url, n);
  const ok = (body: object) => Promise.resolve({ ok: true, status: 200, json: async () => body });
  if (url === 'bridges/index.json') return ok({ tiles: ['2145-1434', '2146-1434', '2147-1434'] });
  if (url === C) return Promise.reject(new Error('offline'));
  if (url === A) return n === 1 ? Promise.reject(new Error('offline')) : ok({ bridges: [] });
  return new Promise((_, reject) => { failB = () => reject(new Error('offline')); });
};

mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.parse('2026-12-15T10:00:00Z') });
const flush = async () => { for (let i = 0; i < 20; i++) await new Promise<void>((r) => setImmediate(r)); };
const wait = async (ms: number) => { for (let left = ms; left > 0; left -= 100) { mock.timers.tick(Math.min(100, left)); await flush(); } };

const H = await import(new URL('bridge-heights.ts', APP).href) as { realHeights(bridges: object[], boxes: number[][]): void };
const bridge = { cls: 'road', pts: [[8.55, 47.37], [8.551, 47.37]], along: [0, 75] };
H.realHeights([bridge], [[8.54, 47.369, 8.62, 47.371]]);
await flush();
check(asked.get(A) === 1 && asked.get(B) === 1, 'both tiles asked for');
await wait(5000);
failB!();
await flush();
await wait(26000); // 31.1 s: the timer has fired, B's wait (till 35 s) not over
check(asked.get(A) === 2, 'A asked for again after its wait');
check(asked.get(B) === 1, 'B not yet: its wait is not over');
await wait(30000);
check(asked.get(B) === 2, 'B asked for again after its wait, the map still');

// C fails at 81 s, while the timer B's failure set (for 91 s) is on; the map moves away from it before that fires, and
// back while C's wait (till 111 s) is on: C is asked for again once it is over, the map still
failB!();
await flush();
await wait(20000);
const wide = [[8.54, 47.369, 8.75, 47.371]], aOnly = [[8.54, 47.369, 8.545, 47.371]];
H.realHeights([bridge], wide);
await flush();
check(asked.get(C) === 1, 'C asked for');
H.realHeights([bridge], aOnly);
await wait(10500); // the timer has fired, nothing wanted then
H.realHeights([bridge], wide);
await flush();
await wait(31000);
check(asked.get(C) === 2, `C asked for again after the map moved away and back (${asked.get(C)})`);

console.log(`\n${passed} passed, ${failed} failed`);
mock.timers.reset();
process.exit(failed ? 1 : 0);
