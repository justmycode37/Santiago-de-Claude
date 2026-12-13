// A buzz when your stop is next (src/alight-buzz.ts): once a ride, only while followed and switched on. Offline;
// exit code 1 on any failure.
//
//   node tools/test_alight_buzz.mts
import { BUZZ, buzzAtStop, buzzDue } from '../src/alight-buzz.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const trip = {};
check(!buzzDue(trip, '1|IC 8|Zürich HB', false, true), 'not followed: no buzz');
check(buzzDue(trip, '1|IC 8|Zürich HB', true, true), 'followed: a buzz…');
check(!buzzDue(trip, '1|IC 8|Zürich HB', true, true), '…once for that ride');
check(buzzDue(trip, '3|S 1|Zug', true, true), 'the next ride buzzes again');
check(!buzzDue(trip, '5|Bus 31|Bahnhof', true, false), 'switched off: no buzz');
check(buzzDue({}, '1|IC 8|Zürich HB', true, true), 'the same ride in a new journey buzzes again');

const calls: unknown[] = [];
Object.defineProperty(globalThis, 'navigator', { value: { vibrate: (p: unknown) => { calls.push(p); return true; } }, configurable: true });
check(buzzAtStop({}, 'a', true, true) && calls.length === 1 && calls[0] === BUZZ, 'vibrates the pattern');
Object.defineProperty(globalThis, 'navigator', { value: {}, configurable: true });
check(buzzAtStop({}, 'a', true, true) === false, 'no vibration in this browser: nothing, and no error');
const nativeCalls: unknown[] = [];
Object.defineProperty(globalThis, 'navigator', { value: { vibrate: () => false }, configurable: true });
(globalThis as unknown as { Capacitor?: unknown }).Capacitor = { Plugins: { AppBridge: { vibrate: (o: unknown) => { nativeCalls.push(o); return Promise.resolve(); } } } };
check(buzzAtStop({}, 'b', true, true) && nativeCalls.length === 1, 'falls back to Android AppBridge.vibrate when WebView blocks vibrate');
Object.defineProperty(globalThis, 'document', { value: { visibilityState: 'hidden' }, configurable: true });
check(buzzAtStop({}, 'c', true, true) === false && nativeCalls.length === 1, 'does not buzz via native fallback while page is hidden');
delete (globalThis as unknown as { document?: unknown }).document;
delete (globalThis as unknown as { Capacitor?: unknown }).Capacitor;

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exit(1);
