// When the new look asks for what stands on the map in 3D: once the map is seen, or the page over it has what it shows and rests.
//   node --experimental-test-module-mocks apps/web/tests/test_look_pace.mts
import { deepEq, eq, finish, group, testAsync } from './test-util.mts';
const g = globalThis as unknown as Record<string, unknown>;
type Pace = typeof import('../src/app/map13-pace.ts');
let n = 0;
/** The module in a page of its own, whose clock is set by hand. */
async function page(look: string | undefined) {
  const dataset: Record<string, string> = look ? { look } : {},
    timers: [() => void, number][] = [];
  let told: (() => void) | null = null;
  const was = globalThis.setTimeout;
  Object.assign(g, {
    document: { documentElement: { dataset }, querySelectorAll: () => [] },
    requestIdleCallback: (fn: () => void) => fn(),
    MutationObserver: class {
      constructor(fn: () => void) {
        told = fn;
      }
      observe() {}
      disconnect() {
        told = null;
      }
    },
    setTimeout: (fn: () => void, ms: number) => (timers.push([fn, ms]), 0),
  });
  const m = (await import(`../src/app/map13-pace.ts?${n++}`)) as Pace;
  const asked: string[] = [];
  m.when3dWanted(() => asked.push('3d'));
  return {
    m,
    asked,
    set: (d: Record<string, string>) => (Object.assign(dataset, d), told?.()),
    run: (most: number) =>
      timers
        .splice(0)
        .filter(([fn, ms]) => (ms <= most ? (fn(), false) : true))
        .forEach((t) => timers.push(t)),
    done: () => {
      g.setTimeout = was;
    },
  };
}

group('What stands on the map in 3D');
await testAsync('on a phone it waits behind Now, until Now has its departures and rests', async () => {
  const p = await page('13');
  p.set({ size: 'phone', page: 'now' });
  p.run(5000);
  eq(p.asked.length, 0, 'Now is still loading');
  p.m.restsOverMap();
  p.run(5000);
  deepEq([p.asked, p.m.is3dWanted()], [['3d'], true]);
  p.m.when3dWanted(() => p.asked.push('at once'));
  eq(p.asked.length, 2, 'from then on at once');
  p.done();
});
await testAsync('at once when the map is opened, on the desktop, and, whatever comes, after ten seconds', async () => {
  for (const seen of [
    { size: 'phone', page: 'map' },
    { size: 'desktop', page: 'now' },
    { size: 'phone', page: 'now', busy: '' },
  ] as Record<string, string>[]) {
    const p = await page('13');
    eq(p.asked.length, 0, 'the page is not there yet');
    p.set(seen);
    eq(p.asked.length, 1, JSON.stringify(seen));
    p.run(20_000);
    eq(p.asked.length, 1, 'once');
    p.done();
  }
  const p = await page('13');
  p.set({ size: 'phone', page: 'now' });
  p.run(10_000);
  eq(p.asked.length, 1);
  p.done();
});
finish('look pace');
