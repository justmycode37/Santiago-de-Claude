// Suggested add-ons (src/extensions/suggest.ts): when a card may be offered, "Not now" (two weeks), "Never", the ✕
// twice, one suggestion a visit, no card in the introduction or at a critical moment of a followed trip, and the
// contexts (a ski or bike area in season, a search for a hike, the number of journeys planned). Offline; exit code 1
// on any failure.
//
//   node tools/test_suggest.mts
import { useBackend, type Backend } from '../src/store.ts';
import {
  allowed, areaContext, createSuggester, critical, DISMISSALS_FOR_NEVER, faresReady, isHikeTerm, JOURNEYS_FOR_FARES, SNOOZE_MS,
  SUGGESTIONS_KEY, type Area, type Offer, type SuggestId, type SuggesterDeps,
} from '../src/extensions/suggest.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
class MemoryStorage implements Backend {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const DAY = 24 * 3600_000;
const JAN = Date.UTC(2027, 0, 15, 10), JULY = Date.UTC(2027, 6, 15, 10);

/** A visit: the page's part is a stand-in that records the cards and answers them. */
function visit(storage: Backend, o: { now?: number; installed?: SuggestId[]; quiet?: () => boolean } = {}) {
  useBackend(storage);
  const clock = { now: o.now ?? JAN };
  const shown: Offer[] = [], got: SuggestId[] = [], taken: string[] = [];
  let answer: Parameters<SuggesterDeps['show']>[1] | null = null;
  const s = createSuggester({
    now: () => clock.now,
    unavailable: (id) => !!o.installed?.includes(id),
    quiet: o.quiet || (() => false),
    show: (offer, done) => { shown.push(offer); answer = done; return () => taken.push(offer.id); },
    get: (id) => { got.push(id); return Promise.resolve(); },
  });
  return { s, clock, shown, got, taken, reply: (a: 'get' | 'not-now' | 'never' | 'x' | 'ignored') => answer!(a) };
}

console.log('one suggestion a visit');
{
  const v = visit(new MemoryStorage());
  check(v.s.offer('station-3d') && v.shown.length === 1, 'the first is shown');
  check(!v.s.offer('hiking') && v.shown.length === 1, 'a second, of any add-on, is not');
  v.reply('get');
  check(!v.s.offer('ski') && v.shown.length === 1, 'not even after the first was answered: next visit');
  check(v.got.join() === 'station-3d', '"Get" asks the host to install it');
}

console.log('not offered');
{
  const inst = visit(new MemoryStorage(), { installed: ['ar'] });
  check(!inst.s.offer('ar') && !inst.shown.length, 'an add-on that is installed (or cannot run here)');
  const intro = visit(new MemoryStorage(), { quiet: () => true });
  check(!intro.s.offer('events') && !intro.shown.length, 'while the introduction is open or at a critical moment');
  let quiet = true;
  const later = visit(new MemoryStorage(), { quiet: () => quiet });
  later.s.offer('fares');
  quiet = false;
  check(later.s.offer('fares') && later.shown.length === 1, 'a refused offer does not use up the visit');
}

console.log('"Not now": two weeks');
{
  const storage = new MemoryStorage();
  const a = visit(storage);
  a.s.offer('hiking');
  a.reply('not-now');
  const b = visit(storage, { now: JAN + 13 * DAY });
  check(!b.s.offer('hiking'), 'not for 13 days');
  check(b.s.offer('ski') && b.shown.length === 1, 'another add-on is not held back by it');
  const c = visit(storage, { now: JAN + SNOOZE_MS + 1 });
  check(c.s.offer('hiking'), 'after two weeks it comes again');
  check(allowed(SUGGESTIONS_KEY.get(), 'ski', JAN), 'allowed() reads the same');
}

console.log('"Never" and the ✕ twice');
{
  const storage = new MemoryStorage();
  const a = visit(storage);
  a.s.offer('mtb');
  a.reply('never');
  check(!visit(storage, { now: JAN + 400 * DAY }).s.offer('mtb'), 'Never: not after a year');

  const s2 = new MemoryStorage();
  const x1 = visit(s2);
  x1.s.offer('events');
  x1.reply('x');
  check(!visit(s2, { now: JAN + 5 * DAY }).s.offer('events'), 'the first ✕ is Not now');
  const x2 = visit(s2, { now: JAN + 20 * DAY });
  check(x2.s.offer('events'), 'it comes again after two weeks…');
  x2.reply('x');
  check(DISMISSALS_FOR_NEVER === 2 && !visit(s2, { now: JAN + 900 * DAY }).s.offer('events'), '…and the second ✕ is Never');

  const s3 = new MemoryStorage();
  const l1 = visit(s3);
  l1.s.offer('ar');
  l1.s.withdraw();
  check(l1.taken.join() === 'ar', 'a card whose context ended is taken away');
  check(!visit(s3, { now: JAN + DAY }).s.offer('ar'), 'and counts as a ✕ (Not now)');
  l1.s.withdraw();
  check(l1.taken.length === 1, 'taken away once');
  const l2 = visit(s3, { now: JAN + 30 * DAY });
  l2.s.offer('ar');
  l2.reply('ignored');
  check(!visit(s3, { now: JAN + 90 * DAY }).s.offer('ar'), 'left unanswered twice: Never');
}

console.log('what is kept');
{
  const storage = new MemoryStorage();
  const v = visit(storage);
  v.s.offer('ski');
  v.reply('not-now');
  check(JSON.parse(storage.data.get('suggestions')!).notes.ski.until === JAN + SNOOZE_MS, 'stored under "suggestions" with the time it comes back');
  storage.setItem('suggestions', '{not json');
  check(visit(storage).s.offer('ski'), 'unreadable: nothing is held back');
  storage.setItem('suggestions', JSON.stringify({ v: 1, notes: { ski: { never: true }, bogus: { never: true }, hiking: { until: 'x', x: -3 } }, planned: 'many' }));
  const k = SUGGESTIONS_KEY.get();
  check(k.notes.ski?.never === true && !('bogus' in k.notes) && !k.notes.hiking?.until && k.planned === 0, 'only what is valid is read');
}

console.log('journeys planned');
{
  const storage = new MemoryStorage();
  const v = visit(storage);
  for (let i = 1; i < JOURNEYS_FOR_FARES; i++) v.s.planned();
  check(!faresReady(SUGGESTIONS_KEY.get().planned), 'not before N');
  v.s.planned();
  check(faresReady(SUGGESTIONS_KEY.get().planned) && SUGGESTIONS_KEY.get().planned === JOURNEYS_FOR_FARES, 'at N');
}

console.log('areas, hikes, a followed trip');
{
  const ski: Area[] = [{ id: 'a', n: 'Arosa', b: [9.6, 46.7, 9.7, 46.8] }];
  const mtb: Area[] = [{ id: 'b', n: 'Arosa bike', b: [9.6, 46.7, 9.7, 46.8] }];
  const arosa: [number, number] = [9.65, 46.75];
  check(areaContext(arosa, 14, JAN, ski, mtb) === 'ski', 'in a ski area in winter: ski');
  check(areaContext(arosa, 14, JULY, ski, mtb) === 'mtb', 'in a bike area in summer: bike');
  check(areaContext(arosa, 12, JAN, ski, mtb) === null, 'too far out: nothing');
  check(areaContext([8.5, 47.4], 15, JAN, ski, mtb) === null, 'outside the areas: nothing');
  check(areaContext(arosa, 14, Date.UTC(2027, 3, 30, 12), ski, mtb) === 'ski' && areaContext(arosa, 14, Date.UTC(2027, 4, 1, 12), ski, mtb) === 'mtb', 'ski to the end of April, bikes from May');
  check(['hikes near Zürich', 'Wanderung Säntis', 'randonnée Valais', 'sentiero Ticino', 'trail'].every(isHikeTerm), 'hike words, in the four languages');
  check(!['Zürich HB', 'Bern', 'ski', 'hi', ''].some(isHikeTerm), 'other searches are not');
  check(!critical(null), 'no trip followed: not critical');
  check(critical({ on: 'ride', toDeparture: null }), 'on a ride: critical');
  check(critical({ on: 'foot', toDeparture: 3 * 60_000 }), 'on foot with the ride leaving in 3 minutes: critical');
  check(!critical({ on: 'foot', toDeparture: 12 * 60_000 }) && !critical({ on: 'foot', toDeparture: null }), 'on foot with time to spare, or no more rides: quiet');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
