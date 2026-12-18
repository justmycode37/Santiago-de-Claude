// Tests for noticing a new version of the app (src/app-update.ts): the build named by a page, whether the server's
// page is another build than the running one, and when an app returning to the foreground asks. Pure; offline.
//
//   node tools/test_app_update.mts
import { buildOf, isNewBuild, updateCheckDue, CHECK_AFTER_HIDDEN_MS as HOUR } from '../src/app-update.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

console.log('buildOf');
const page = (name: string) => `<html><script type="module" src="./${name}"></script></html>`;
check(buildOf(page('main-ABCDEF23.js')) === 'main-ABCDEF23.js', 'finds the script of a page');
check(buildOf('./chunks/main-ABCDEF23.js') === 'main-ABCDEF23.js', 'finds it in a path (the attribute of the running script)');
check(buildOf('<html>no script</html>') === '', 'a page without one: empty');
check(buildOf('') === '', 'nothing: empty');
check(buildOf('main-abcdef23.js') === '', 'not a name the build writes (lower case)');

console.log('isNewBuild');
check(isNewBuild('main-AAAAAAAA.js', 'main-BBBBBBBB.js'), 'another script: newer');
check(!isNewBuild('main-AAAAAAAA.js', 'main-AAAAAAAA.js'), 'the same: not newer');
check(!isNewBuild('main-AAAAAAAA.js', ''), 'the server\'s build unknown (not a page, an error page): not newer');
check(!isNewBuild('', 'main-BBBBBBBB.js'), 'the running build unknown (a dev server): not newer');

console.log('updateCheckDue');
const now = 10 * HOUR;
check(updateCheckDue(now - HOUR, now, false), 'hidden for an hour: ask');
check(updateCheckDue(now - 5 * HOUR, now, false), 'hidden for longer: ask');
check(!updateCheckDue(now - HOUR + 1, now, false), 'hidden for a little less: do not ask');
check(!updateCheckDue(null, now, false), 'never seen hidden: do not ask');
check(!updateCheckDue(now - 5 * HOUR, now, true), 'a journey is followed: do not ask');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
