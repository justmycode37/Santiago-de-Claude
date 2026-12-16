// Departures near you on opening (src/nearby-open.ts): when the app opens on the nearest stop's board by itself.
import assert from 'node:assert/strict';
import { plainOpen, shouldShowNearby, type NearbyState } from '../src/nearby-open.ts';

let passed = 0, failed = 0;
function check(name: string, run: () => void) {
  try { run(); passed++; console.log('  ok    ' + name); } catch (e) { failed++; console.log('  FAIL  ' + name + '\n        ' + (e as Error).message.split('\n').join('\n        ')); }
}

console.log('a plain open');
check('the bare address', () => assert.equal(plainOpen('', ''), true));
check('an empty hash', () => assert.equal(plainOpen('#', ''), true));
check('another query (?kante)', () => assert.equal(plainOpen('', '?kante=x'), true));
check('the app icon\'s Departures', () => assert.equal(plainOpen('#go=departures', ''), false));
check('a shortcut', () => assert.equal(plainOpen('#go=home', ''), false));
check('a shared journey', () => assert.equal(plainOpen('#r=abc', ''), false));
check('Settings', () => assert.equal(plainOpen('#settings', ''), false));
check('a place shared to the app', () => assert.equal(plainOpen('', '?text=geo:47.3769,8.5417'), false));
check('a demonstration walk', () => assert.equal(plainOpen('', '?walk=zurich-hb'), false));
check('a trip resumed', () => assert.equal(plainOpen('', '?resume=1'), false));
check('a new visit', () => assert.equal(plainOpen('', '', 'navigate'), true));
check('a reload (a board closed before it stays closed)', () => assert.equal(plainOpen('', '', 'reload'), false));
check('Back into the page', () => assert.equal(plainOpen('', '', 'back_forward'), false));

console.log('whether the board opens');
const ok: NearbyState = { enabled: true, introDone: true, layerOpen: false, permission: 'granted', located: true, online: true, engineUp: true, touched: false };
check('all in place', () => assert.equal(shouldShowNearby(ok), true));
for (const [name, change] of [
  ['the switch is off', { enabled: false }],
  ['the introduction is not done', { introDone: false }],
  ['something is open (a search typed, a stop tapped)', { layerOpen: true }],
  ['location is not allowed yet (it would have to ask)', { permission: 'prompt' }],
  ['location is refused', { permission: 'denied' }],
  ['the engine is down or switched off (only an error card)', { engineUp: false }],
  ['you tapped, typed or moved the map meanwhile', { touched: true }],
  ['the browser cannot tell', { permission: null }],
  ['no fix came', { located: false }],
  ['offline', { online: false }],
] as [string, Partial<NearbyState>][]) check('not when ' + name, () => assert.equal(shouldShowNearby({ ...ok, ...change }), false));

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
