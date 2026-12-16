// The introduction's two questions, asked after the first journey search (src/first-answers.ts): when the card is
// due, that it is asked once per answer and not forever, and what is kept. Offline; exit code 1 on any failure.
//
//   node tools/test_first_answers.mts
import { useBackend, type Backend } from '../src/store.ts';
import { afterIntroduction, ASKED_KEY, closed, due, MAX_VISITS, onList, shownOnVisit, type Asked } from '../src/first-answers.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
class MemoryStorage implements Backend {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const s = new MemoryStorage();
useBackend(s);

console.log('who is asked');
check(!due(ASKED_KEY.get()), 'a device that used the app before (nothing kept): never');
ASKED_KEY.set(afterIntroduction());
check(due(ASKED_KEY.get()), 'a device that has just finished the introduction: yes');
check(s.getItem('first-answers') === '{"v":1,"state":"pending","shown":0}', 'kept as { v: 1, state, shown }');

console.log('on the journeys list');
{
  let a: Asked | null = ASKED_KEY.get();
  const first = onList(a, false);
  check(first.show && first.keep!.shown === 1, 'the first list shows it, and counts the visit');
  const again = onList(a, true);
  check(again.show && again.keep === null, 'the list drawn again (every few seconds) shows it and counts nothing more');
  a = shownOnVisit(a!);
  check(due(a) && due(shownOnVisit(a)) && !due({ ...a, shown: MAX_VISITS }), 'unanswered, it is shown on up to three visits');
  check(!onList({ ...a, shown: MAX_VISITS }, false).show, 'then it is left alone');
  // the third visit counts its showing (shown: 3): the list drawn again a few seconds later keeps the card being answered
  const last = onList({ ...a, shown: MAX_VISITS - 1 }, false);
  check(last.show && last.keep!.shown === MAX_VISITS && onList(last.keep, true).show, 'the last visit keeps its card until it is answered');
  check(!onList(closed(last.keep!, 'done'), true).show, 'and not after');
}

console.log('answered and skipped');
{
  const a = ASKED_KEY.get()!;
  check(!due(closed(a, 'done')) && !due(closed(a, 'skipped')), 'neither is asked again');
  check(!onList(closed(a, 'skipped'), false).show, 'and the list has no card');
}

console.log('what is read');
{
  s.setItem('first-answers', '{not json');
  check(ASKED_KEY.get() === null, 'unreadable: not asked');
  s.setItem('first-answers', '{"v":1,"state":"later"}');
  check(ASKED_KEY.get() === null, 'a state it does not know: not asked');
  s.setItem('first-answers', '{"v":1,"state":"pending","shown":-4}');
  check(ASKED_KEY.get()!.shown === 0, 'a count that is not valid is nothing');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
