// Tests for the engine's features coming back after the page started offline (src/app/live-engine.ts start()): back
// online the feature list (GetMeta) is asked for at once, not at the next 30 s retry, and the vehicles are drawn again
// as it arrives, also when it was asked for by a call's answer and not by this module. live-engine.ts is imported as it
// is, with the parts of the page it imports stubbed. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_reconnect.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const settle = () => new Promise((r) => setTimeout(r, 0));

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, import.meta.url).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const nothing = () => {};

// the engine as the page sees it: its feature list (meta) known or not, every GetMeta asked, the listeners of its arrival
const engine = { known: false, asked: [] as (boolean | undefined)[], listeners: new Set<() => void>(), answer: null as object | null };
const arrive = () => { engine.known = true; for (const fn of [...engine.listeners]) fn(); };
fake('../src/engine.ts', { KANTE: { base: 'https://engine.test', RETRY_MS: 30000, ok: () => engine.known,
  ready: async (force?: boolean) => { engine.asked.push(force); return engine.answer; },
  onMeta: (fn: () => void) => { engine.listeners.add(fn); return () => engine.listeners.delete(fn); } } });
let vehDrawn = 0;
const journey: { conn: object | null; req: number } = { conn: null, req: 1 };
fake('../src/app/live-vehicles.ts', { platformOf: () => '', vehUpdate: () => { vehDrawn++; } });
fake('../src/app/state.ts', { journey, tracking: { geoVersion: 0 } });
fake('../src/app/journey-steps.ts', { applyLiveTimes: nothing, fmtTime: () => '', isRide: () => false, liveMs: () => 0, syncEnds: nothing });
fake('../src/app/tracking.ts', { tripLive: () => true });
fake('../src/app/sheet-content.ts', { queueSheet: nothing, renderHead: nothing, renderSheet: nothing });
fake('../src/app/pill.ts', { updatePillTimes: nothing, updateProgress: nothing });
fake('../src/app/routing.ts', { refineWalks: nothing });
fake('../src/live.ts', { KANTE_LIVE: { isLive: () => true, liveInfoOf: () => ({}) } });
fake('../src/engine-journey.ts', { KanteJourney: {} });
fake('../src/now.ts', { nowMs: () => Date.now() });
fake('../src/app/live-say.ts', { seeLive: nothing, sayLiveChanges: nothing });
fake('../src/app/trip-reminders.ts', { seeRides: nothing });

const windowEvents: Record<string, (() => void)[]> = {};
Object.assign(globalThis, {
  addEventListener: (type: string, fn: () => void) => { (windowEvents[type] ||= []).push(fn); },
  document: { hidden: false, body: { classList: { contains: () => false } }, addEventListener: nothing },
});
const LE: { start(): void } = await import(new URL('../src/app/live-engine.ts', import.meta.url).href);

console.log('1. the page starts offline: the feature list is asked for, and fails');
LE.start();
await settle();
check(engine.asked.length === 1 && engine.asked[0] === undefined, 'asked once as the page starts');

console.log('2. back online: it is asked for again at once, whether or not a journey is planned');
journey.conn = null;
windowEvents.online.forEach((f) => f());
await settle();
check(engine.asked.length === 2 && engine.asked[1] === true, `asked again on "online", forced (${engine.asked.length} asks)`);

console.log('3. the features arrive: the vehicles are drawn again');
const before = vehDrawn;
arrive();
check(vehDrawn === before + 1, 'drawn once, when the list arrives (not at the next poll)');

console.log('4. back online with the features known: not asked again');
journey.conn = { parts: [] };
windowEvents.online.forEach((f) => f());
await settle();
check(engine.asked.length === 2, `no ask (${engine.asked.length} asks)`);
process.stdout.write('', () => { console.log(`\n${passed} passed, ${failed} failed`); process.exit(failed ? 1 : 0); });
