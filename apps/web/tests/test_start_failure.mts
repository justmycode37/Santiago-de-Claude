// The message of a page that cannot start (apps/web/src/start-failure.ts, shown by apps/web/src/inline/start-guard.ts): which one, in
// which language, and when none, and that the page's script runs to its end before DOMContentLoaded (no top-level
// await). Offline; exit code 1 on any failure.
//
//   node apps/web/tests/test_start_failure.mts
import esbuild from 'esbuild';
import vm from 'node:vm';
import { inlineScript } from '../scripts/build.mts';
import { MESSAGES, failureFor, messageLanguage } from '../src/start-failure.ts';
import type { Failure, MessageLanguage } from '../src/start-failure.ts';
import { WEB, check, finish, settle } from './test-util.mts';

const state = (webgl2: boolean, started: boolean, recovering = false, shown: Failure | null = null, modern = true) => ({
  modern,
  webgl2,
  started,
  recovering,
  shown,
});

check(failureFor(state(false, false), 'load') === 'no-webgl', 'without WebGL 2: the message at load');
check(
  failureFor(state(true, false, false, null, false), 'load') === 'outdated',
  'a browser too old for the script: that message at load',
);
check(
  failureFor(state(false, false, false, null, false), 'load') === 'outdated',
  'too old and without WebGL 2: to update, not about WebGL',
);
check(
  failureFor(state(true, false), 'load') === null,
  "with WebGL 2: nothing at load (the page's script has not run yet)",
);
check(failureFor(state(true, true), 'ready') === null, 'started by DOMContentLoaded: nothing');
check(failureFor(state(true, false), 'ready') === 'crashed', 'not started by DOMContentLoaded: "Something went wrong"');
check(failureFor(state(true, false, true), 'ready') === null, 'not started, but updated.ts may reload: nothing yet');
check(
  failureFor(state(true, false), 'gave-up') === 'crashed',
  'updated.ts gave up on a script that did not load: "Something went wrong"',
);
check(
  failureFor(state(true, true), 'gave-up') === null,
  'updated.ts gave up on a file loaded after the start (apps/web/src/engine.ts): nothing',
);
check(
  failureFor(state(false, false, false, 'no-webgl'), 'ready') === null,
  'the WebGL message shown: it stays, no second one',
);
check(
  failureFor(state(true, false, false, 'crashed'), 'gave-up') === null,
  '"Something went wrong" shown: no second one',
);

// DOMContentLoaded waits for the page's script only while it runs synchronously: a top-level await anywhere in what
// it imports (MapLibre too) would let the event come before data-started. esbuild refuses one in an IIFE.
let main = '';
const iife = (() => {
  try {
    main = esbuild.buildSync({
      absWorkingDir: WEB,
      entryPoints: ['src/main.ts'],
      bundle: true,
      format: 'iife',
      define: { __RULES__: '"rules.wasm"' },
      write: false,
      logLevel: 'silent',
      external: ['three', 'three/addons/*'],
    }).outputFiles[0].text;
    return null;
  } catch (e) {
    return (e as Error).message;
  }
})();
check(
  iife === null,
  `src/main.ts and what it imports: no top-level await${iife ? ` (${iife.split('\n').slice(0, 3).join(' ')})` : ''}`,
);

check(messageLanguage('de', ['fr-CH']) === 'de', 'the chosen language wins over the browser');
check(messageLanguage('it-CH', 'de') === 'it', 'a region tag: its language');
check(messageLanguage('uk', ['de']) === 'en', 'a chosen language we do not have: English');
check(messageLanguage(null, ['sv-SE', 'fr-CH', 'de']) === 'fr', "no choice: the first of the browser's we have");
check(messageLanguage(null, 'DE-ch') === 'de', 'a single tag, any case');
check(messageLanguage(undefined, undefined) === 'en' && messageLanguage('', []) === 'en', 'nothing known: English');

for (const failure of Object.keys(MESSAGES) as Failure[]) {
  for (const lang of ['en', 'de', 'fr', 'it'] as MessageLanguage[]) {
    const m = MESSAGES[failure][lang];
    check(m.title.length > 0 && m.hint.length > 0, `${failure} ${lang}: title and hint`);
    check((failure === 'crashed') === !!m.reload, `${failure} ${lang}: a Reload button only for a crash`);
  }
}
check(
  /WebGL/.test(MESSAGES['no-webgl'].en.hint) && /hardware acceleration/.test(MESSAGES['no-webgl'].en.hint),
  'the browser message names WebGL and hardware acceleration',
);

// The two scripts of the <head> together (start-guard.ts, updated.ts) on a page of stubs: which failed script shows the message.
const inline = ['start-guard', 'updated'].map((f) => inlineScript(true, `src/inline/${f}.ts`, {}));
check(
  !/\?\.\D|\?\?|catch ?\{|\.\.\./.test(inline[0]),
  'start-guard.ts is built as ES2015: a browser too old for the app can read it',
);
const MAIN = 'https://app.test/main-ABCDEFGH.js',
  INDEX = 'https://app.test/station-index-0123456789.js',
  LAYOUTS = 'https://app.test/station-layout-index-0123456789.js';
/** The page: `failing` are the scripts that do not load, `status` what the server says of them (0: no connection), `sw` whether
 *  a worker controls it, `starts` whether main.ts runs to its end; `reloaded`: it has reloaded for them once already. */
async function page(o: {
  failing: string[];
  status: number;
  starts: boolean | 'main';
  sw?: boolean;
  reloaded?: boolean;
  old?: string;
  session?: Map<string, string>;
}) {
  const attrs = new Map<string, string>(),
    session = o.session ?? new Map<string, string>(),
    ready: (() => void)[] = [];
  let reloads = 0,
    askedForRules = false;
  const el = () => ({
    style: {},
    setAttribute() {},
    append() {},
    addEventListener() {},
    focus() {},
    getContext: () => ({ getExtension: () => null }),
  });
  const root = {
    dataset: {},
    append() {},
    hasAttribute: (k: string) => attrs.has(k),
    getAttribute: (k: string) => attrs.get(k) ?? null,
    setAttribute: (k: string, v: string) => {
      attrs.set(k, v);
    },
    removeAttribute: (k: string) => {
      attrs.delete(k);
    },
  };
  const g: Record<string, unknown> = {
    document: {
      documentElement: root,
      getElementById: () => null,
      baseURI: MAIN,
      readyState: 'loading',
      createElement: el,
      querySelectorAll: () => [],
      addEventListener: (_: string, f: () => void) => ready.push(f),
    },
    URL,
    URLSearchParams,
    AbortSignal,
    history: { state: null },
    console: { error() {} },
    navigator: {
      languages: ['en'],
      serviceWorker: { addEventListener() {}, controller: o.sw ? { postMessage() {} } : null },
    },
    localStorage: { getItem: () => null },
    sessionStorage: {
      getItem: (k: string) => (o.reloaded ? '1' : (session.get(k) ?? null)),
      setItem: (k: string, v: string) => session.set(k, v),
    },
    location: {
      hash: '',
      search: '',
      reload: () => {
        reloads++;
      },
    },
    fetch: async (url: string) => {
      if (url === 'https://app.test/rules.wasm') askedForRules = true;
      if (!o.status) throw new TypeError('Failed to fetch');
      return { ok: o.status === 200, status: o.status };
    },
  };
  g.window = g;
  vm.createContext(g);
  if (o.old) vm.runInContext(o.old, g);
  for (const code of inline) vm.runInContext(code, g);
  const atLoad = attrs.get('data-start-failure') ?? null;
  for (const src of o.failing) (g.scriptFailed as (src: string) => void)(src);
  if (o.starts === 'main') vm.runInContext(main, g);
  else if (o.starts) root.setAttribute('data-started', '');
  ready.forEach((f) => f());
  const atReady = attrs.get('data-start-failure') ?? null;
  await settle(3);
  return { atLoad, atReady, shown: attrs.get('data-start-failure') ?? null, reloads, askedForRules };
}
if (main) {
  const r = await page({ failing: [], status: 0, starts: 'main' });
  check(
    r.askedForRules && !r.atReady && r.shown === 'crashed',
    'main signals startup synchronously and shows recovery when Rust cannot load',
  );
}
for (const src of [INDEX, LAYOUTS])
  for (const [what, status, sw, reloaded] of [
    ['offline', 0, false, false],
    ['gone, reloaded for it already', 404, false, true],
    ['the server fails', 500, true, false],
  ] as const) {
    const r = await page({ failing: [src], status, sw, reloaded, starts: true });
    check(
      !r.atReady && !r.shown && !r.reloads,
      `${src.replace(/^.*\//, '')} failed (${what}), the app started: no message, no reload`,
    );
    const early = await page({ failing: [src], status, sw, reloaded, starts: false });
    check(
      early.atReady === 'crashed',
      `${src.replace(/^.*\//, '')} failed (${what}), main.ts threw: the message, not held back`,
    );
  }
{
  const r = await page({ failing: [INDEX], status: 404, starts: true });
  check(r.reloads === 1 && !r.shown, 'a station index that is gone: the page reloads, without the message');
  const gone = await page({ failing: [MAIN], status: 404, starts: false });
  check(gone.reloads === 1 && !gone.shown, "the page's script is gone: it reloads, without the message");
  const again = await page({ failing: [MAIN], status: 404, reloaded: true, starts: false });
  check(
    !again.reloads && !again.atReady && again.shown === 'crashed',
    'still gone after that reload: the message, once that is known',
  );
  const both = await page({ failing: [INDEX, MAIN], status: 0, starts: false });
  check(
    !both.reloads && !both.atReady && both.shown === 'crashed',
    "offline, both failed: the message is for the page's script",
  );
}
{
  const session = new Map<string, string>(),
    load = (failing: string, status: number) => page({ failing: [failing], status, sw: true, starts: true, session });
  const first = await load(INDEX, 404),
    second = await load(INDEX, 200);
  check(
    first.reloads === 1 && !second.reloads,
    'a station index gone, then failing once more though the server has it: one reload in all',
  );
}
{
  const blocks = (error: string) => `Function = function () { throw new ${error}('refused'); };`;
  for (const [what, old] of [
    [
      'no lookbehind (Safari before 16.4)',
      `{ const R = RegExp; RegExp = function (s, f) { if (/\\(\\?<[=!]/.test(s)) throw new SyntaxError('invalid group specifier name'); return new R(s, f); }; }`,
    ],
    ['no static blocks', blocks('SyntaxError')],
  ]) {
    const r = await page({ failing: [], status: 200, old, starts: false });
    check(
      r.atLoad === 'outdated' && r.shown === 'outdated' && !r.reloads,
      `${what}: "too old" at load, and it stays (${r.atLoad}, ${r.shown})`,
    );
  }
  const csp = await page({ failing: [], status: 200, old: blocks('EvalError'), starts: true });
  check(!csp.atLoad && !csp.shown, `a Content-Security-Policy without 'unsafe-eval': no message (${csp.shown})`);
}

finish();
