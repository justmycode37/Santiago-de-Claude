// What is tapped before the app has come is kept, and done once when it has (apps/web/src/app/app-bridge.ts).
//   node --experimental-test-module-mocks apps/web/tests/test_early_taps.mts
import fs from 'node:fs';
import { askedFor } from '../src/extensions/start-time.ts';
import { APP_URL, assert, deepEq, eq, finish, group, test, testAsync } from './test-util.mts';
const dataset: { page?: string } = { page: 'now' };
Object.assign(globalThis, {
  document: { documentElement: { dataset } },
  localStorage: { getItem: () => null, setItem() {}, removeItem() {} },
  addEventListener() {},
});
interface Bridge {
  setAppLoader(fn: () => Promise<void>): void;
  registerAppActions(a: object): void;
  runApp(fn: () => void): void;
}
const bridge = (await import(new URL('app-bridge.ts', APP_URL).href)) as Bridge;
const done: string[] = [];

group('Taps before the app has come');
await testAsync('the app could not be loaded: nothing is done, and nothing thrown', async () => {
  bridge.setAppLoader(() => Promise.resolve());
  bridge.runApp(() => done.push('lost'));
  await new Promise((r) => setTimeout(r, 0));
  deepEq(done, []);
});
await testAsync(
  'done once it has come, in their order and only on the page they were made on, and at once from then on',
  async () => {
    let come!: () => void;
    const app = new Promise<void>((r) => {
      come = r;
    });
    bridge.setAppLoader(() => app);
    bridge.runApp(() => done.push('first'));
    bridge.runApp(() => done.push('second'));
    dataset.page = 'explore';
    bridge.runApp(() => done.push('on a page that was left'));
    dataset.page = 'now';
    await new Promise((r) => setTimeout(r, 0));
    deepEq(done, [], 'not before');
    bridge.registerAppActions({ on3D() {} });
    come();
    await new Promise((r) => setTimeout(r, 0));
    deepEq(done, ['first', 'second']);
    bridge.runApp(() => done.push('now'));
    eq(done.at(-1), 'now');
  },
);
test('a text shared to the app is something asked for: the page Now does not start in its place', () => {
  assert(
    askedFor('', '?text=Bundesplatz%20Bern', null) && !askedFor('', '?utm_source=x', null) && !askedFor('', '', null),
  );
  assert(
    !/const askedFor\b/.test(fs.readFileSync(new URL('../src/main.ts', import.meta.url), 'utf8')),
    'src/main.ts has no copy of its own',
  );
});
finish('early_taps');
