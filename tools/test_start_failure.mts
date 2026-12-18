// The message of a page that cannot start (src/start-failure.ts, shown by src/inline/start-guard.ts): which one, in
// which language, and when none, and that the page's script runs to its end before DOMContentLoaded (no top-level
// await). Offline; exit code 1 on any failure.
//
//   node tools/test_start_failure.mts
import esbuild from 'esbuild';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { MESSAGES, failureFor, messageLanguage } from '../src/start-failure.ts';
import type { Failure, MessageLanguage } from '../src/start-failure.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const state = (webgl2: boolean, started: boolean, recovering = false, shown: Failure | null = null) => ({ webgl2, started, recovering, shown });

check(failureFor(state(false, false), 'load') === 'no-webgl', 'without WebGL 2: the message at load');
check(failureFor(state(true, false), 'load') === null, 'with WebGL 2: nothing at load (the page\'s script has not run yet)');
check(failureFor(state(true, true), 'ready') === null, 'started by DOMContentLoaded: nothing');
check(failureFor(state(true, false), 'ready') === 'crashed', 'not started by DOMContentLoaded: "Something went wrong"');
check(failureFor(state(true, false, true), 'ready') === null, 'not started, but updated.ts may reload: nothing yet');
check(failureFor(state(true, false), 'gave-up') === 'crashed', 'updated.ts gave up on a script that did not load: "Something went wrong"');
check(failureFor(state(true, true), 'gave-up') === null, 'updated.ts gave up on a file loaded after the start (src/engine.ts): nothing');
check(failureFor(state(false, false, false, 'no-webgl'), 'ready') === null, 'the WebGL message shown: it stays, no second one');
check(failureFor(state(true, false, false, 'crashed'), 'gave-up') === null, '"Something went wrong" shown: no second one');

// DOMContentLoaded waits for the page's script only while it runs synchronously: a top-level await anywhere in what
// it imports (MapLibre too) would let the event come before data-started. esbuild refuses one in an IIFE.
const iife = (() => {
  try {
    esbuild.buildSync({ absWorkingDir: path.dirname(path.dirname(fileURLToPath(import.meta.url))), entryPoints: ['src/main.ts'], bundle: true, format: 'iife', write: false, logLevel: 'silent', external: ['three', 'three/addons/*'] });
    return null;
  } catch (e) { return (e as Error).message; }
})();
check(iife === null, `src/main.ts and what it imports: no top-level await${iife ? ` (${iife.split('\n').slice(0, 3).join(' ')})` : ''}`);

check(messageLanguage('de', ['fr-CH']) === 'de', 'the chosen language wins over the browser');
check(messageLanguage('it-CH', 'de') === 'it', 'a region tag: its language');
check(messageLanguage('uk', ['de']) === 'en', 'a chosen language we do not have: English');
check(messageLanguage(null, ['sv-SE', 'fr-CH', 'de']) === 'fr', 'no choice: the first of the browser\'s we have');
check(messageLanguage(null, 'DE-ch') === 'de', 'a single tag, any case');
check(messageLanguage(undefined, undefined) === 'en' && messageLanguage('', []) === 'en', 'nothing known: English');

for (const failure of Object.keys(MESSAGES) as Failure[]) {
  for (const lang of ['en', 'de', 'fr', 'it'] as MessageLanguage[]) {
    const m = MESSAGES[failure][lang];
    check(m.title.length > 0 && m.hint.length > 0, `${failure} ${lang}: title and hint`);
    check((failure === 'crashed') === !!m.reload, `${failure} ${lang}: a Reload button only for a crash`);
  }
}
check(/WebGL/.test(MESSAGES['no-webgl'].en.hint) && /hardware acceleration/.test(MESSAGES['no-webgl'].en.hint), 'the browser message names WebGL and hardware acceleration');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
