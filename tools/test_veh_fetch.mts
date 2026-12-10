// The map's live vehicles fetched one box at a time (oneAtATime in src/live.ts, used by src/app/live-vehicles.ts):
// a new box's first fetch, asked for while the old box's is on its way, is made as soon as that one ends (not on the
// next poll 15 s later); never two at once, a poll's tick for the same box skipped, a box no longer wanted dropped.
// Offline; exit code 1 on any failure.
//
//   node tools/test_veh_fetch.mts
import { oneAtATime } from '../src/live.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));

// a fake engine: each fetch waits until the test lets it answer
function setup() {
  let req = 1, open = 0, most = 0;
  const started: string[] = [], waiting: (() => void)[] = [];
  const fetch = oneAtATime(async (box: string) => {
    started.push(box);
    open++;
    most = Math.max(most, open);
    await new Promise<void>((r) => waiting.push(r));
    open--;
  }, (id) => id === req);
  const answer = async () => { waiting.shift()?.(); await tick(); await tick(); };
  return { fetch, started, answer, most: () => most, setReq: (n: number) => { req = n; } };
}

console.log('a pan while the old box is fetched');
{
  const t = setup();
  t.fetch('A', 1);
  t.setReq(2); // the map moved on
  t.fetch('B', 2);
  check(t.started.join() === 'A', 'B waits for A (never two at once)');
  await t.answer();
  check(t.started.join() === 'A,B', 'B is fetched as soon as A answers');
  await t.answer();
  check(t.most() === 1, 'at most one fetch on its way');
}

console.log("a poll's tick for the same box while it is fetched");
{
  const t = setup();
  t.fetch('A', 1);
  t.fetch('A', 1);
  await t.answer();
  check(t.started.join() === 'A', 'skipped, as before (no fetch right after)');
}

console.log('several pans while one fetch is on its way');
{
  const t = setup();
  t.fetch('A', 1);
  t.setReq(2); t.fetch('B', 2);
  t.setReq(3); t.fetch('C', 3);
  await t.answer();
  check(t.started.join() === 'A,C', 'only the latest box is fetched next');
  await t.answer();
  check(t.started.join() === 'A,C', 'and nothing after it');
}

console.log('a box no longer wanted when the fetch ends (stopped, or the stream is back)');
{
  const t = setup();
  t.fetch('A', 1);
  t.fetch('B', 2);
  t.setReq(5); // vehStop() or another box meanwhile
  await t.answer();
  check(t.started.join() === 'A', 'dropped');
  t.fetch('D', 5);
  check(t.started.join() === 'A,D', 'the next fetch runs at once');
  await t.answer();
}

console.log('a fetch that fails');
{
  let n = 0;
  const fetch = oneAtATime(async (box: string) => { n++; if (box === 'A') throw new Error('engine down'); }, () => true);
  await fetch('A', 1).catch(() => {});
  await fetch('B', 2);
  check(n === 2, 'does not leave the fetches stuck');
  const seen: string[] = [];
  let fail!: (e: Error) => void;
  const fetch2 = oneAtATime(async (box: string) => { seen.push(box); if (box === 'A') await new Promise((_, no) => { fail = no; }); }, () => true);
  const a = fetch2('A', 1).catch(() => {});
  fetch2('B', 2);
  fail(new Error('engine down'));
  await a; await tick();
  check(seen.join() === 'A,B', 'the box asked for meanwhile is still fetched at once');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
