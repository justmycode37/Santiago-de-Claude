// Tests for noticing a new version of the app (apps/web/src/app-update.ts): the build named by a page, whether the server's
// page is another build than the running one, and when an app returning to the foreground asks, and what it then offers (with a fake page). Pure; offline.
//
//   node apps/web/tests/test_app_update.mts
import {
  buildOf,
  isNewBuild,
  updateCheckDue,
  updateWatcher,
  CHECK_AFTER_HIDDEN_MS as HOUR,
} from '../src/app-update.ts';
import { check, finish } from './test-util.mts';

console.log('buildOf');
const page = (name: string) => `<html><script type="module" src="./${name}"></script></html>`;
check(buildOf(page('main-ABCDEF23.js')) === 'main-ABCDEF23.js', 'finds the script of a page');
check(
  buildOf('./chunks/main-ABCDEF23.js') === 'main-ABCDEF23.js',
  'finds it in a path (the attribute of the running script)',
);
check(buildOf('<html>no script</html>') === '', 'a page without one: empty');
check(buildOf('') === '', 'nothing: empty');
check(buildOf('main-abcdef23.js') === '', 'not a name the build writes (lower case)');

console.log('isNewBuild');
check(isNewBuild('main-AAAAAAAA.js', 'main-BBBBBBBB.js'), 'another script: newer');
check(!isNewBuild('main-AAAAAAAA.js', 'main-AAAAAAAA.js'), 'the same: not newer');
check(!isNewBuild('main-AAAAAAAA.js', ''), "the server's build unknown (not a page, an error page): not newer");
check(!isNewBuild('', 'main-BBBBBBBB.js'), 'the running build unknown (a dev server): not newer');

console.log('updateCheckDue');
const now = 10 * HOUR;
check(updateCheckDue(now - HOUR, now, false), 'hidden for an hour: ask');
check(updateCheckDue(now - 5 * HOUR, now, false), 'hidden for longer: ask');
check(!updateCheckDue(now - HOUR + 1, now, false), 'hidden for a little less: do not ask');
check(!updateCheckDue(null, now, false), 'never seen hidden: do not ask');
check(!updateCheckDue(now - 5 * HOUR, now, true), 'a journey is followed: do not ask');

console.log('updateWatcher');
const OLD = 'main-AAAAAAAA.js',
  NEW = 'main-BBBBBBBB.js';
/** A fake page: `served` is what the server's page names; the clock, `hidden` and `following` are set by the test. */
function fake(over: { running?: string; served?: string; fail?: boolean } = {}) {
  const f = {
    clock: 0,
    hidden: false,
    following: false,
    served: over.served ?? NEW,
    fetches: 0,
    offers: 0,
    release: null as (() => void) | null,
    hold: false,
  };
  const w = updateWatcher({
    running: over.running ?? OLD,
    hidden: () => f.hidden,
    following: () => f.following,
    now: () => f.clock,
    fetchPage: () => {
      f.fetches++;
      return over.fail
        ? Promise.reject(new Error('offline'))
        : new Promise<string>((ok) => {
            const done = () => ok(page(f.served));
            if (f.hold) f.release = done;
            else done();
          });
    },
    offer: () => {
      f.offers++;
    },
  });
  /** Hidden at the clock's time, back after `ms`, and the answer awaited. */
  const away = async (ms: number) => {
    f.hidden = true;
    w.hide();
    f.clock += ms;
    f.hidden = false;
    w.visible();
    await new Promise((r) => setTimeout(r, 0));
  };
  return { f, w, away };
}
{
  const t = fake();
  await t.away(HOUR);
  check(t.f.fetches === 1 && t.f.offers === 1, 'an hour away, a newer build: asked, offered');
  await t.away(HOUR);
  check(t.f.fetches === 2 && t.f.offers === 1, 'the same build again: asked, not offered twice');
  t.f.served = 'main-CCCCCCCC.js';
  await t.away(HOUR);
  check(t.f.offers === 2, 'a build newer still: offered');
}
{
  const t = fake();
  await t.away(HOUR - 1);
  check(t.f.fetches === 0, 'away for less than an hour: not asked');
}
{
  const t = fake({ running: '' });
  await t.away(HOUR);
  t.w.workerSaysNewer();
  check(t.f.fetches === 0 && t.f.offers === 0, 'a dev build (no hash): nothing asked, nothing offered');
}
{
  const t = fake({ served: OLD });
  await t.away(HOUR);
  check(t.f.fetches === 1 && t.f.offers === 0, 'the server has the running build: not offered');
}
{
  const t = fake({ fail: true });
  await t.away(HOUR);
  check(t.f.fetches === 1 && t.f.offers === 0, 'no connection: nothing offered');
}
{
  const t = fake();
  t.f.following = true;
  await t.away(HOUR);
  check(t.f.fetches === 0 && t.f.offers === 0, 'a journey is followed: not even asked');
}
{
  const t = fake();
  t.f.hold = true;
  t.f.hidden = true;
  t.w.hide();
  t.f.clock += HOUR;
  t.f.hidden = false;
  t.w.visible();
  t.f.following = true;
  t.f.release!();
  await new Promise((r) => setTimeout(r, 0));
  check(t.f.fetches === 1 && t.f.offers === 0, 'a journey is followed once the answer is there: not offered');
}
{
  const t = fake();
  t.f.hold = true;
  t.f.hidden = true;
  t.w.hide();
  t.f.clock += HOUR;
  t.f.hidden = false;
  t.w.visible();
  t.w.visible(); // (a second visibilitychange while the first is being answered)
  t.f.hidden = true;
  t.f.release!();
  await new Promise((r) => setTimeout(r, 0));
  check(
    t.f.fetches === 1 && t.f.offers === 0,
    'asked once at a time; hidden again when the answer is there: not offered',
  );
}
{
  const t = fake();
  t.w.workerSaysNewer();
  await t.away(HOUR);
  check(t.f.offers === 1, 'the worker has said so: the check does not offer it again');
  t.w.workerSaysNewer();
  check(t.f.offers === 1, 'nor does the worker twice');
}
{
  const t = fake();
  t.f.following = true;
  t.w.workerSaysNewer();
  t.f.following = false;
  t.f.hidden = true;
  t.w.workerSaysNewer();
  check(t.f.offers === 0, 'the worker says so while a journey is followed, or the app is hidden: not offered');
  t.f.hidden = false;
  t.w.workerSaysNewer();
  check(t.f.offers === 1, 'and offered when it is not');
}
{
  const t = fake();
  t.f.following = true;
  t.w.workerSaysNewer();
  await t.away(1000);
  check(t.f.offers === 0, 'the worker says so while a journey is followed: not on coming back during it');
  t.f.following = false;
  await t.away(1000);
  check(t.f.offers === 1 && t.f.fetches === 0, 'but on coming back after it, without the hour');
  await t.away(HOUR);
  check(t.f.offers === 1, 'and once');
}

finish();
