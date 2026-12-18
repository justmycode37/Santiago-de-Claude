// Saved places (src/saved-places.ts): Home, Work and starred places, how they are ordered, that one place is saved
// once, that the search history leaves them alone and shows a saved place once, and that nothing breaks without
// storage. Offline; exit code 1 on any failure.
//
//   node tools/test_saved_places.mts
import * as S from '../src/saved-places.ts';
import * as H from '../src/search-history.ts';
import type { HistoryPlace } from '../src/search-history.ts';
import { useBackend } from '../src/store.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
// one storage for both, as the browser's localStorage is
const fresh = () => { const s = new MemoryStorage(); useBackend(s); H.rememberWhen(() => true); return s; };
const MIN = 60e3;
const T0 = Date.UTC(2026, 10, 29, 12);
const place = (title: string, ll: [number, number], extra: Partial<HistoryPlace> = {}): HistoryPlace =>
  ({ title, sub: '', kind: 'address', origin: 'address', ll, ...extra });
const names = () => S.list().map((e) => `${e.role}:${S.label(e)}`).join(', ');

const KRAMGASSE = place('Kramgasse 12', [7.4512, 46.9478], { sub: '3011 Bern' });
const OFFICE = place('Wankdorf City', [7.4648, 46.9681], { kind: 'station', origin: 'kante', kanteId: 'st:8516161' });
const CAFE = place('Café Fédéral', [7.4440, 46.9467], { kind: 'cafe', origin: 'place', sub: 'Café · 120 m · ★ 4.5 · Open · Bärenplatz 31' });
const ZURICH = place('Zürich HB', [8.5402, 47.3782], { kind: 'station', origin: 'kante', kanteId: 'st:8503000' });

console.log('Home and Work');
fresh();
check(S.get('home') === null && S.get('work') === null && S.count() === 0, 'none set at first');
check(S.setRole('home', KRAMGASSE, T0) && S.get('home')?.p.title === 'Kramgasse 12', 'Home set');
check(S.setRole('work', OFFICE, T0 + MIN) && S.get('work')?.p.kanteId === 'st:8516161', 'Work set, a stop with its engine id');
check(S.setRole('home', place('Spitalgasse 4', [7.4430, 46.9480]), T0 + 2 * MIN) && S.get('home')?.p.title === 'Spitalgasse 4' && S.count() === 2,
  'Home changed: the one before is gone');
check(S.remove(S.get('home')!.id) && S.get('home') === null && S.get('work') !== null, 'Home removed, Work stays');
const pin = place('Dropped pin', [7.43, 46.95], { origin: 'pin' });
check(S.setRole('home', pin, T0) && S.get('home')?.p.origin === 'pin', 'a spot picked on the map can be Home');
check(!S.setRole('home', place('', [7, 46])) && !S.setRole('home', place('Nowhere', [999, 46])), 'not a place without a name or a point');

console.log('order: Home, Work, then the starred ones as starred');
fresh();
S.addFav(CAFE, T0);
S.addFav(ZURICH, T0 + MIN);
S.setRole('work', OFFICE, T0 + 2 * MIN);
S.setRole('home', KRAMGASSE, T0 + 3 * MIN);
check(names() === 'home:Kramgasse 12, work:Wankdorf City, fav:Café Fédéral, fav:Zürich HB', names());

console.log('one place, one entry');
fresh();
check(S.addFav(ZURICH, T0), 'starred');
check(!S.addFav(place('Zürich HB', [8.5403, 47.3783], { kind: 'station', origin: 'gazetteer' }), T0) && S.count() === 1,
  'the same station from swisstopo is the same place: not starred twice');
check(S.setRole('home', ZURICH, T0 + MIN) && names() === 'home:Zürich HB', 'a starred place made Home moves there');
check(!S.addFav(ZURICH, T0 + 2 * MIN) && S.find(ZURICH)?.role === 'home', 'Home cannot be starred as well');
S.setRole('work', ZURICH, T0 + 3 * MIN);
check(names() === 'work:Zürich HB', 'Home made Work moves too (Home offers to be set again)');

console.log('rename');
fresh();
S.addFav(CAFE, T0);
const cafe = S.list()[0];
check(S.rename(cafe.id, '  Coffee   with Anna ') && S.label(S.list()[0]) === 'Coffee with Anna', 'renamed, spaces tidied');
check(S.find(place('Coffee with Anna', CAFE.ll, { origin: 'place' }))?.id === cafe.id, 'found by the name you gave it');
check(S.find(CAFE)?.id === cafe.id, '…and by its own');
check(S.rename(cafe.id, '') && S.label(S.list()[0]) === 'Café Fédéral' && !('name' in S.list()[0]), 'blank: its own name again');
S.rename(cafe.id, 'Café Fédéral');
check(!('name' in S.list()[0]), 'its own name is not kept as yours');
check(!S.rename('nope', 'x'), 'renaming what is not there: false');

console.log('typed text');
fresh();
S.setRole('home', KRAMGASSE, T0);
S.setRole('work', OFFICE, T0);
S.addFav(CAFE, T0);
S.rename(S.find(CAFE)!.id, 'Coffee with Anna');
const typed = (t: string) => S.matching(t, 5).map(S.label).join(', ');
check(typed('home') === 'Kramgasse 12' && typed('wo') === 'Wankdorf City', `"home", "wo": ${typed('home')}; ${typed('wo')}`);
check(typed('kram') === 'Kramgasse 12', 'by its own name');
check(typed('anna') === 'Coffee with Anna' && typed('cafe fed') === 'Coffee with Anna', 'by your name and by its own (accents ignored)');
check(S.matching('xyz', 5).length === 0 && S.matching(' ', 5).length === 0, 'nothing for no match or blank');

console.log('typed text in any script, and the role as the UI names it');
fresh();
S.setRole('home', KRAMGASSE, T0);
S.setRole('work', OFFICE, T0);
S.addFav(CAFE, T0);
S.addFav(ZURICH, T0);
S.addFav(place('Tokyo Station', [139.7671, 35.6812]), T0);
S.rename(S.find(CAFE)!.id, 'Дом друзей');
S.rename(S.find(ZURICH)!.id, 'بيت أمي');
S.rename(S.find({ title: 'Tokyo Station', ll: [139.7671, 35.6812] })!.id, '東京駅');
check(typed('дом') === 'Дом друзей' && typed('ДОМ д') === 'Дом друзей', `Cyrillic name: ${typed('дом')}`);
check(typed('بيت') === 'بيت أمي', 'Arabic name');
check(typed('東京') === '東京駅', 'CJK name');
check(typed('дом zzz') === '', 'a word that matches nothing still excludes');
const labels: Record<string, string> = { Home: 'Zuhause', Work: 'Arbeit' };
(globalThis as any).window = { APP_LANG: { code: 'de', say: (t: string, cb: (t: string) => void) => cb(labels[t] ?? t) } };
check(typed('zuhause') === 'Kramgasse 12' && typed('arb') === 'Wankdorf City', `German labels: ${typed('zuhause')}; ${typed('arb')}`);
check(typed('home') === 'Kramgasse 12', 'the English word still matches');
labels.Home = 'Дом'; labels.Work = 'عمل';
(globalThis as any).window.APP_LANG.code = 'ru';
check(typed('дом').split(', ').includes('Kramgasse 12') && typed('عمل') === 'Wankdorf City', `Cyrillic and Arabic labels: ${typed('дом')}; ${typed('عمل')}`);
delete (globalThis as any).window;

console.log('a saved place that is also recent is offered once');
fresh();
H.record({ k: 'p', p: ZURICH }, T0);
H.record({ k: 'p', p: CAFE }, T0 + MIN);
H.record({ k: 'j', from: KRAMGASSE, to: ZURICH }, T0 + 2 * MIN);
S.addFav(place('Zürich HB', [8.5403, 47.3782], { kind: 'station', origin: 'gazetteer' }), T0); // starred from another source
const recent = () => H.recent(5, S.notSaved()).map(H.entryTitle).join(', ');
check(recent() === 'Kramgasse 12 → Zürich HB, Café Fédéral', `Zürich HB is left out of Recent, the trip is not: ${recent()}`);
S.addFav(CAFE, T0);
S.rename(S.find(CAFE)!.id, 'Coffee with Anna');
check(recent() === 'Kramgasse 12 → Zürich HB', 'renamed, still the same place');
S.remove(S.find(CAFE)!.id);
check(recent() === 'Kramgasse 12 → Zürich HB, Café Fédéral', 'unstarred: back in Recent');

console.log('the search history leaves them alone');
fresh();
S.setRole('home', KRAMGASSE, T0);
S.addFav(CAFE, T0);
H.record({ k: 'p', p: ZURICH }, T0);
check(H.clear() && H.count() === 0 && S.count() === 2, '"Clear search history" keeps the saved places');
H.rememberWhen(() => false);
check(S.addFav(ZURICH, T0) && S.count() === 3 && S.matching('home', 5).length === 1, '"Remember searches" off: still saved and offered');
H.rememberWhen(() => true);

console.log('kept across a reload');
{
  const s = fresh();
  S.setRole('home', KRAMGASSE, T0);
  S.addFav(CAFE, T0 + MIN);
  const raw = s.getItem(S.SAVED_PLACES.KEY.name)!;
  const again = new MemoryStorage(); // what the next visit reads
  again.setItem(S.SAVED_PLACES.KEY.name, raw);
  useBackend(again);
  check(names() === 'home:Kramgasse 12, fav:Café Fédéral', `read back: ${names()}`);
  const stored = JSON.parse(raw);
  const fav = stored.items.find((e: { role: string }) => e.role === 'fav');
  check(stored.v === 1 && Object.keys(fav).sort().join() === 'id,p,role,t', 'version 1, nothing else per entry');
  check(fav.p.sub === 'Café · Bärenplatz 31', `no distance, rating or open now: "${fav.p.sub}"`);
}

console.log('at most MAX_FAVS starred');
fresh();
for (let i = 0; i < S.MAX_FAVS; i++) S.addFav(place(`Fav ${i}`, [7 + i / 100, 46]), T0 + i);
check(S.count() === S.MAX_FAVS && !S.addFav(place('One more', [8, 47]), T0 + 99) && S.count() === S.MAX_FAVS, `${S.MAX_FAVS}, then no more`);
check(S.setRole('home', place('One more', [8, 47]), T0 + 99) && S.count() === S.MAX_FAVS + 1, 'Home is not one of them');

console.log('stored data that is not right');
const bad = fresh();
bad.setItem(S.SAVED_PLACES.KEY.name, JSON.stringify({ v: 1, items: [
  { id: 'a', role: 'home', t: T0, p: KRAMGASSE },
  { id: 'b', role: 'home', t: T0, p: OFFICE },                                     // a second Home
  { id: 'c', role: 'fav', t: T0, p: { ...CAFE, kind: '<img src=x onerror=alert(1)>' } },
  { id: 'd', role: 'boss', t: T0, p: CAFE },
  { id: 'e', role: 'fav', t: 'x', p: CAFE },
  { id: 'a', role: 'fav', t: T0, p: ZURICH },                                       // the same id
  { id: 'f', role: 'fav', t: T0, p: { ...KRAMGASSE, ll: [7.45121, 46.9478] } },    // Home again
  { id: 'g', role: 'fav', t: T0, p: CAFE, name: 'x'.repeat(500) },
  null, 7,
] }));
check(names() === 'home:Kramgasse 12, fav:Café Fédéral', `only what is right is read: ${names()}`);
bad.setItem(S.SAVED_PLACES.KEY.name, '{not json');
check(S.list().length === 0 && S.addFav(CAFE, T0) && S.count() === 1, 'unreadable data: empty, and written anew');

console.log('storage blocked');
useBackend(null);
check(!S.setRole('home', KRAMGASSE, T0) && !S.addFav(CAFE, T0) && S.list().length === 0, 'no storage: nothing kept, nothing thrown');
const throwing = { getItem(): string { throw new Error('SecurityError'); }, setItem(): void { throw new Error('QuotaExceeded'); }, removeItem(): void { throw new Error('SecurityError'); } };
useBackend(throwing);
check(!S.addFav(CAFE, T0) && S.list().length === 0 && S.find(CAFE) === null && S.matching('home', 3).length === 0, 'storage that throws: false and empty');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
