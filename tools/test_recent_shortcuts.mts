// The recent places and trips on the Android app's icon (src/recent-shortcuts.ts): which history entries become
// shortcuts, the address each opens, and none with the history off. Offline; exit code 1 on any failure.
//
//   node tools/test_recent_shortcuts.mts
import * as H from '../src/search-history.ts';
import * as S from '../src/saved-places.ts';
import type { HistoryPlace } from '../src/search-history.ts';
import { useBackend } from '../src/store.ts';
import { RECENT_SHORTCUTS, recentOf, recentShortcuts } from '../src/recent-shortcuts.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
let on = true;
const fresh = () => { useBackend(new MemoryStorage()); on = true; H.rememberWhen(() => on); };
const MIN = 60e3;
const T0 = Date.now() - 60 * MIN;
const place = (title: string, ll: [number, number], extra: Partial<HistoryPlace> = {}): HistoryPlace =>
  ({ title, sub: '', kind: 'station', origin: 'kante', ll, ...extra });
const THUN = place('Thun', [7.6296, 46.7548], { kanteId: 'st:8507100' });
const ZURICH = place('Zürich HB', [8.5402, 47.3782], { kanteId: 'st:8503000' });
const BERN = place('Bern', [7.4391, 46.9490], { kanteId: 'st:8507000' });
const CAFE = place('Café Fédéral', [7.4440, 46.9467], { kind: 'cafe', origin: 'place' });
const labels = () => recentShortcuts().map((s) => s.label).join(', ');

console.log('Which entries');
fresh();
check(recentShortcuts().length === 0, 'an empty history: none');
H.record({ k: 'p', p: THUN }, T0);
H.record({ k: 'p', p: ZURICH }, T0 + MIN);
H.record({ k: 'c', key: 'restaurant', label: 'Restaurants' }, T0 + 2 * MIN);
check(labels() === 'Zürich HB, Thun', `the newest places first, no category (${labels()})`);
H.record({ k: 'j', from: BERN, to: THUN }, T0 + 3 * MIN);
check(labels() === 'Bern → Thun, Zürich HB' && RECENT_SHORTCUTS === 2, `a trip too, ${RECENT_SHORTCUTS} at most (${labels()})`);
S.setRole('home', ZURICH, T0 + 4 * MIN);
check(labels() === 'Bern → Thun, Thun', `a place saved as Home is left out: it has its own shortcut (${labels()})`);
H.record({ k: 'p', p: CAFE }, T0 + 5 * MIN);
check(labels() === 'Café Fédéral, Bern → Thun', `any place, not only stops (${labels()})`);

console.log('The address');
const first = recentShortcuts()[0];
check(first.link === `#go=recent&id=${first.id}` && recentOf(first.link) === first.id, 'its link names the entry, and is read back');
check(recentOf('#go=recent&id=') === null && recentOf('#go=home') === null && recentOf('#go=recent&id=a b') === null
  && recentOf('#go=recent&id=abc&x=1') === null, 'nothing else is read as one');

console.log('History off or cleared');
on = false;
check(recentShortcuts().length === 0, 'switched off: none (the app takes them away)');
on = true;
H.clear();
check(recentShortcuts().length === 0, 'cleared: none');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
