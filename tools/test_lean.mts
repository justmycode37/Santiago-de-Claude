// The lean default: who counts as a new device (it starts with no add-ons) and who as one that used the app before
// (it keeps every feature it had), src/first-visit-rule.ts. Offline; exit code 1 on any failure.
//
//   node tools/test_lean.mts
import { extensionsDecided, firstVisit, hadFeaturesBefore, usedBefore } from '../src/first-visit-rule.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const kept = (o: Record<string, string>) => (k: string) => (k in o ? o[k] : null);

console.log('a new device');
{
  const v = firstVisit(kept({}), null, false);
  check(v.show && v.onboarding === 'started' && v.lean, 'sees the introduction, and keeps "no add-ons" at once');
  // the introduction ends (onboarding done) before the add-ons start: the choice kept at the first visit still holds
  const later = kept({ onboarding: 'done', 'app-extensions': '{"v":1,"on":{}}', 'app-settings': '{}' });
  check(!hadFeaturesBefore(later), 'it is not mistaken for a device from before the add-ons once the introduction is done');
  check(firstVisit(kept({ onboarding: 'started' }), null, false).lean, 'one that never finished the introduction is new as well');
  check(firstVisit(kept({}), '', false).lean, '?intro on a new device: lean too');
  const link = firstVisit(kept({}), null, true);
  check(link.lean && !link.show && link.onboarding === null, 'a shared link or a resume: no introduction, but lean all the same');
  // that visit keeps the location before the add-ons start: the choice kept first still holds
  check(!hadFeaturesBefore(kept({ 'app-extensions': '{"v":1,"on":{}}', lastLocation: '[8.5,47.4]' })), 'its location kept after does not make it a device from before the add-ons');
  const next = firstVisit(kept({ 'app-extensions': '{"v":1,"on":{}}' }), null, false);
  check(!next.show && next.onboarding === 'done' && !next.lean, 'its next ordinary visit: a used device, no introduction');
  check(firstVisit(kept({ 'app-extensions': '{"v":1,"on":{}}', onboarding: 'started' }), null, false).show, 'an introduction left unfinished still comes back');
  check(firstVisit(kept({ 'app-extensions': '{"v":1,"on":{}}', onboarding: 'done' }), '', false).show, '?intro still shows it again');
}

console.log('a device that used the app before');
{
  for (const key of ['app-settings', 'app-language', 'lastLocation', 'theme', 'event-preferences']) {
    const v = firstVisit(kept({ [key]: 'x' }), null, false);
    check(!v.show && v.onboarding === 'done' && !v.lean, `${key} kept: no introduction, no lean choice written`);
    check(usedBefore(kept({ [key]: 'x' })) && hadFeaturesBefore(kept({ [key]: 'x' })), `${key} kept: it keeps the features it had`);
  }
  check(hadFeaturesBefore(kept({ onboarding: 'done' })), 'the introduction done, nothing chosen yet (before the add-ons): all features kept');
  const mine = kept({ onboarding: 'done', 'app-settings': '{}', 'app-extensions': '{"v":1,"on":{"ski":true}}' });
  check(extensionsDecided(mine) && !hadFeaturesBefore(mine), 'one that has chosen its add-ons is never given all of them again');
  check(!firstVisit(mine, null, false).lean, 'and never has its choice overwritten');
  check(!firstVisit(kept({ 'app-settings': '{}' }), '', false).lean, '?intro on a used device does not make it lean');
}

console.log('?intro=0 (tests, screen recordings)');
{
  const v = firstVisit(kept({}), '0', false);
  check(!v.show && v.onboarding === 'done' && !v.lean, 'no introduction; the device counts as one that has everything, as before');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
