// The permission for the position was taken back while the page was closed: the next start opens the map elsewhere, asks for no tile of the last place and
// shows no picture of it (src/place-kept.ts). The scripts are the page's own as they are built: src/inline/early.ts, which loads the first tiles while no
// service worker does, and src/main.ts, which opens the map and the app.
//   node --experimental-test-module-mocks apps/web/tests/test_place_kept.mts
import esbuild from 'esbuild';
import path from 'node:path';
import vm from 'node:vm';
import { inlineScript } from '../scripts/build.mts';
import { WEB, eq, fakeClassList, finish, memStorage, nothing, ok, testAsync } from './test-util.mts';

const early = inlineScript(false, 'src/inline/early.ts', {});
/** What reads the last place when it runs. (Their own files need a whole page.) */
const readers = new Set(['./app/map.ts', './app-boot.ts', './shell/frame.ts']);
const main = await bundleMain();
async function bundleMain(): Promise<string> {
  const built = await esbuild.build({
    entryPoints: [path.join(WEB, 'src/main.ts')],
    bundle: true,
    write: false,
    format: 'iife',
    logLevel: 'silent',
    plugins: [
      {
        name: 'readers',
        setup(build) {
          build.onResolve({ filter: /^\.\// }, ({ path: file, importer }) =>
            importer.endsWith('/main.ts') && (readers.has(file) || file === './rules.ts')
              ? { path: file, namespace: 'reader' }
              : undefined,
          );
          build.onLoad({ filter: /./, namespace: 'reader' }, ({ path: file }) => ({
            contents: readers.has(file)
              ? `opened.push([${JSON.stringify(file)}, localStorage.getItem('lastLocation')]);`
              : 'export const loadRules = async () => {};',
          }));
        },
      },
    ],
  });
  return built.outputFiles[0].text;
}

const LAST = '[8.5403,47.3779]',
  STYLE = {
    version: 8,
    sources: { base: { type: 'vector', tiles: ['https://tiles.test/{z}/{x}/{y}.pbf'], minzoom: 0, maxzoom: 14 } },
    layers: [{ id: 'land', type: 'fill', source: 'base', 'source-layer': 'land' }],
  };
const settle = () => new Promise((r) => setTimeout(r, 20));
interface Visit {
  state: 'granted' | 'denied' | 'prompt';
  granted: boolean;
  script: 'early' | 'main';
  /** The browser takes its time to say. */
  answer?: Promise<void>;
}
/** One start of the page, with what the last one kept. */
function visit({ state, granted, script, answer }: Visit) {
  const kept = memStorage({ lastLocation: LAST, 'map-picture': '{}', ...(granted && { 'map-granted-v1': '1' }) }),
    asked: string[] = [],
    opened: [string, string | null][] = [];
  const picture = { there: true, remove: () => (picture.there = false) };
  const html = {
    dataset: (script === 'main' ? { look: '13' } : {}) as Record<string, string>,
    setAttribute: nothing,
    removeAttribute: nothing,
    hasAttribute: () => false,
  };
  const g: Record<string, unknown> = {
    console: { ...console, error: nothing, warn: nothing },
    localStorage: kept,
    opened,
    navigator: {
      userAgent: 'test',
      permissions: { query: () => (answer ?? Promise.resolve()).then(() => ({ state })) },
    },
    document: {
      documentElement: html,
      readyState: 'complete',
      baseURI: 'https://app.test/',
      body: { classList: fakeClassList(), children: [], append: nothing },
      addEventListener: nothing,
      querySelectorAll: () => [],
      querySelector: () => null,
      getElementById: (id: string) => (id === 'mapPicture' && picture.there ? picture : null),
      createElement: () => ({ setAttribute: nothing, append: nothing, dataset: {}, style: {} }),
    },
    location: { hash: '', search: '', href: 'https://app.test/' },
    history: { state: script === 'main' ? { layers: { layers: [{ k: 'home' }] } } : null },
    innerWidth: 1200,
    innerHeight: 800,
    devicePixelRatio: 1,
    performance,
    addEventListener: nothing,
    removeEventListener: nothing,
    matchMedia: () => ({ matches: false, addEventListener: nothing }),
    requestAnimationFrame: (fn: () => void) => setTimeout(fn, 0),
    // (4 s until MapLibre came, half a second for the browser's answer)
    setTimeout: (fn: () => void, ms = 0) => setTimeout(fn, ms / 20),
    clearTimeout,
    URL,
    URLSearchParams,
    AbortController,
    AbortSignal,
    DOMException,
    TextDecoder,
    TextEncoder,
    Response,
    Blob,
    fetch: async (url: string) => {
      asked.push(String(url));
      return new Response(JSON.stringify(STYLE));
    },
  };
  g.window = g.self = g;
  vm.createContext(g);
  vm.runInContext(script === 'early' ? early : main, g);
  return {
    kept,
    asked,
    opened,
    picture,
    tiles: () => asked.filter((a) => a.startsWith('https://tiles.test/')),
  };
}
/** (Zürich is in column 8580 of the tiles) */
const inZurich = (url: string) => /\/14\/85(7|8)\d\//.test(url);

await testAsync(
  'while the page may know the position, or asks for it each time, it opens at the last place',
  async () => {
    for (const how of [
      { state: 'granted', granted: true },
      { state: 'prompt', granted: false },
    ] as const) {
      const start = visit({ ...how, script: 'early' });
      await settle();
      ok(start.tiles().length > 0 && start.tiles().every(inZurich), `${how.state}: the first tiles are of it`);
      eq(start.kept.getItem('lastLocation'), LAST);
      const app = visit({ ...how, script: 'main' });
      await settle();
      ok(app.opened.length > 1 && app.opened.every(([, place]) => place === LAST), `${how.state}: so is the map`);
    }
  },
);

for (const how of [
  { state: 'prompt', granted: true },
  { state: 'denied', granted: true },
  { state: 'denied', granted: false },
] as const)
  await testAsync(`the permission was taken back (${how.state}, ${how.granted ? '' : 'not '}noted)`, async () => {
    const start = visit({ ...how, script: 'early' });
    await settle();
    ok(start.tiles().length > 0 && !start.tiles().some(inZurich), 'the first tiles are of elsewhere');
    eq([start.kept.getItem('lastLocation'), start.kept.getItem('map-picture')], [null, null]);
    ok(!start.picture.there, 'nor is its picture shown');

    let say = nothing;
    const app = visit({ ...how, script: 'main', answer: new Promise((r) => (say = r)) });
    await new Promise((r) => setTimeout(r, 5));
    eq(app.opened, [], 'nothing reads the last place before the browser has said');
    say();
    await settle();
    ok(app.opened.some(([file]) => file === './app/map.ts') && app.opened.length > 1, 'the map and the app open');
    ok(
      app.opened.every(([, place]) => place === null),
      'and know no last place',
    );
    // (the worker is not told yet: src/app/map-keep.ts)
    eq(app.kept.getItem('map-granted-v1'), how.granted ? '1' : null);
  });

finish();
process.exit(process.exitCode ?? 0);
