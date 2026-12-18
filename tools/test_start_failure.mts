// The message of a page that cannot start (src/start-failure.ts, shown by src/inline/start-guard.ts): which one, in
// which language, and when none. Offline; exit code 1 on any failure.
//
//   node tools/test_start_failure.mts
import { MESSAGES, failureFor, messageLanguage } from '../src/start-failure.ts';
import type { Failure, MessageLanguage } from '../src/start-failure.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const state = (webgl2: boolean, started: boolean, shown: Failure | null = null) => ({ webgl2, started, shown });

check(failureFor(state(false, false), 'load') === 'no-webgl', 'without WebGL 2: the message at load');
check(failureFor(state(true, false), 'load') === null, 'with WebGL 2: nothing at load');
check(failureFor(state(true, false), 'error') === 'crashed', 'an error before the start finished: "Something went wrong"');
check(failureFor(state(true, true), 'error') === null, 'an error after the start: silent');
check(failureFor(state(false, false, 'no-webgl'), 'error') === null, 'main.ts throwing after the WebGL message: it stays');
check(failureFor(state(true, false, 'crashed'), 'error') === null, 'a second error: no second message');
check(failureFor(state(false, false), 'error') === 'no-webgl', 'an error before the load check, without WebGL 2: that message');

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
