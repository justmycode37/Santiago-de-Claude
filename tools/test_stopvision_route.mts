// Scan's "your next ride" (checkRoute in src/stopvision.ts): the edge of the stop the engine's departure leaves from,
// matched by its platform label as the edges' keys are written (platformKey in src/util.ts). Exit code 1 on any failure.
//
//   node tools/test_stopvision_route.mts

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// Scan without its types: they bring in most of the page (as tools/scan-ocr-bench/bench.mts)
interface Live { found: boolean; edge: number | null; exact: boolean }
interface Scan { STOPVISION: { _debug: {
  setApp(app: unknown): void;
  checkRoute(route: { uic: string; line: string; to?: string; time?: string }): Promise<void>;
  routeLive(): Live | null;
} } }
(globalThis as Record<string, unknown>).window = globalThis; // what Scan needs of a page as it loads
const { STOPVISION } = await import('../src/stopvision.ts' as string) as Scan;
const SV = STOPVISION._debug;

// a stop with three edges, keyed as platform-index.ts keys them; no bearings, so only the label can name one
const edges = ['6', '7', 'H'].map((key) => ({ ref: key, key, ll: [7.44, 46.95], bearing: null }));
console.log('the departure board\'s platform label → the edge');
for (const [label, want] of [['7', 1], ['Gleis 7', 1], ['7A-D', 1], ['Kante H', 2], ['h', 2], ['–', null], ['', null]] as const) {
  SV.setApp({
    PLATFORMS: new Map([['8507000', { name: 'Bern', mode: 'train', edges }]]),
    due: async () => ({ due: [{ line: { name: 'IR 15' }, headsign: 'Luzern', quayLabel: label, etaS: 120 }] }),
  });
  await SV.checkRoute({ uic: '8507000', line: 'IR 15', to: 'Luzern', time: `2026-12-10T10:0${passed + failed}:00Z` });
  const live = SV.routeLive();
  check(live && live.found && live.edge === want && live.exact === (want != null), `"${label}": edge ${want} (${JSON.stringify(live)})`);
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
