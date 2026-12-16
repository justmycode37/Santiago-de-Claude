// The crowding and the price a row of the list of journeys shows (src/journey-extras.ts): which ride is the busiest, in
// which class, what the price says (Half Fare, first class, an estimate), and the limiter that keeps the fare service's
// requests few. Pure functions, offline. Exit code 1 on any failure.
//
//   node tools/test_journey_extras.mts
import { FareTrouble, busiestRide, callCrowd, crowdWord, estimate, fareRequests, limiter, priceText, rideCrowd, rowPrice, ticketMoney } from '../src/journey-extras.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const call = (first?: number, second?: number) => (first === undefined && second === undefined ? {} : { occupancy: { first, second } });

console.log('crowding');
check(callCrowd(call(1, 3), 2) === 3 && callCrowd(call(1, 3), 1) === 1, 'a call has a level for each class');
check(callCrowd({}, 2) === 0 && callCrowd(call(0, 0), 2) === 0 && callCrowd(call(9, 9), 2) === 0 && callCrowd(null, 1) === 0, 'no forecast, or one that is not a level: 0');
check(rideCrowd([call(1, 1), call(2, 3), call(1, 1)], 2) === 3, 'a ride is as full as its fullest stretch');
check(rideCrowd([call(1, 1), call(1, 1), call(3, 3)], 2) === 1, 'the last call is not ridden on: its forecast is for after you got off');
check(rideCrowd([call(3, 2), call(1, 1)], 1) === 3 && rideCrowd([call(3, 2), call(1, 1)], 2) === 2, 'the class asked for');
check(rideCrowd([call(), call()], 2) === 0 && rideCrowd([], 2) === 0, 'a ride without forecasts: 0');
const a = { stops: [call(1, 2), call(1, 1), call()] }, b = { stops: [call(2, 3), call(2, 2), call()] }, c = { stops: [call(2, 3), call()] };
check(busiestRide([a, b], 2).ride === 1 && busiestRide([a, b], 2).level === 3, 'the busiest ride of a journey');
check(busiestRide([b, c], 2).ride === 0, 'equal rides: the first');
check(busiestRide([{ stops: [call(), call()] }, { stops: [call(), call()] }], 2).ride === -1, 'none known: no ride');
check(busiestRide([], 2).level === 0, 'no ride at all');
check(crowdWord(3) === 'Very busy' && crowdWord(2) === 'Busy' && crowdWord(1) === null && crowdWord(0) === null, 'words for busy and very busy, none for few people or unknown');

console.log('price');
check(ticketMoney(20) === 'CHF 20' && ticketMoney(20.8) === 'CHF 20.80' && ticketMoney(0) === 'CHF 0', 'CHF, whole francs without cents');
const quote = { fare: 51, halfFare: 25.5, first: { fare: 86, halfFare: 43 } };
check(rowPrice(quote, false, 2)?.amount === 51, 'full fare, second class');
check(rowPrice(quote, true, 2)?.amount === 25.5 && rowPrice(quote, true, 2)?.half === true, 'Half Fare applies when the traveller has it');
check(rowPrice(quote, false, 1)?.amount === 86 && rowPrice(quote, true, 1)?.amount === 43, 'first class when the traveller rides it');
check(rowPrice({ fare: 51, halfFare: 25.5 }, false, 1) === null, 'a first class the service did not price is not made up');
check(rowPrice({ fare: 51, halfFare: null }, true, 2) === null && rowPrice({ fare: 51 }, false, 2)?.amount === 51, 'a rate the service did not give: none');
check(rowPrice(null, false, 2) === null && rowPrice({ fare: NaN, halfFare: -1 }, false, 2) === null && rowPrice({ fare: NaN, halfFare: -1 }, true, 2) === null, 'no quote, or an amount that is not one: none');
check(rowPrice({ fare: 0, halfFare: 0 }, false, 2)?.amount === 0, 'CHF 0 is a price');
check(priceText(rowPrice(quote, true, 2)!) === 'CHF 25.50', 'the text of a price');
const saved = { fare: 56, halfFare: 28 };
check(estimate(saved, true, 2)?.amount === 28 && estimate(saved, false, 2)?.amount === 56, 'an estimate from the price saved for the route, at the traveller\'s rate');
check(estimate(saved, false, 2)?.estimate === true && rowPrice(quote, false, 2)?.estimate === false, 'it is marked as an estimate');
check(priceText(estimate(saved, true, 2)!) === '≈ CHF 28', 'and written with ≈');
check(estimate(saved, false, 1) === null && estimate(null, false, 2) === null && estimate({ fare: 56, halfFare: null }, true, 2) === null, 'none for the first class, without a saved price, or without that rate');

console.log('limiter');
{
  const lim = limiter(2);
  let running = 0, peak = 0, finished = 0;
  const gates: (() => void)[] = [];
  const task = () => new Promise<number>((resolve) => { running++; peak = Math.max(peak, running); gates.push(() => { running--; finished++; resolve(finished); }); });
  const all = [1, 2, 3, 4, 5].map(() => lim.run(task));
  check(gates.length === 2 && lim.size === 5, 'two run, three wait');
  gates.shift()!();
  await Promise.resolve(); await Promise.resolve(); await Promise.resolve();
  check(gates.length === 2 && peak === 2, 'a finished task lets the next start, never more than two together');
  lim.drop();
  check(lim.size === 2, 'drop forgets those not started, not those running');
  while (gates.length) { gates.shift()!(); await new Promise((r) => setTimeout(r, 0)); }
  const got = await Promise.all(all);
  check(finished === 3 && got.slice(3).every((v) => v === undefined), 'those dropped settle with nothing');
  const failing = limiter(1);
  check((await failing.run(() => Promise.reject(new Error('x')))) === undefined && (await failing.run(async () => 7)) === 7, 'a task that fails does not stop the ones after it');
}

console.log('the fare service\'s requests');
{
  // a made-up service: each request waits for the test to answer it (a price, null for none, or an error)
  type Key = { id: string };
  let clock = 1000;
  const calls: { key: Key; signal: AbortSignal; answer: (v: number | null) => void; fail: (e: unknown) => void }[] = [];
  const fetchQuote = (key: Key, signal: AbortSignal) => new Promise<number | null>((answer, fail) => {
    calls.push({ key, signal, answer, fail });
    signal.addEventListener('abort', () => fail(new DOMException('ended', 'AbortError')));
  });
  const settle = () => new Promise((r) => setTimeout(r, 0));
  const keys = ['a', 'b', 'c', 'd', 'e'].map((id) => ({ id }));
  const [a, b, c, d, e] = keys;
  const fares = fareRequests<Key, number>(fetchQuote, { max: 2, now: () => clock });
  const list = {}, done: string[] = [];
  const want = (k: Key, of: object = list, wanted = () => true) => fares.want(k, of, wanted, () => done.push(k.id));

  fares.setList(list);
  keys.forEach((k) => want(k));
  check(calls.length === 2 && fares.size === 5, 'two asked at a time, the others wait');
  keys.forEach((k) => want(k));
  check(fares.size === 5, 'a row seen again is not queued again (once per list)');
  calls[0].answer(51);
  calls[1].answer(null);
  await settle();
  check(fares.answer(a) === 51 && fares.answer(b) === null && done.join() === 'a,b', 'a price and a clean "none" are kept, and the rows told');
  check(calls.length === 4, 'the next two go');
  want(a); want(b);
  check(calls.length === 4 && fares.size === 3, 'an answered journey is not asked again');
  // the service is overloaded: c fails, d's answer still counts, e (waiting) is dropped
  calls[2].fail(new FareTrouble(60_000));
  await settle();
  check(fares.answer(c) === undefined, 'no answer (trouble) is not kept as "no price"');
  check(fares.size === 1 && calls.length === 4, 'trouble drops what was waiting');
  calls[3].answer(20);
  await settle();
  check(fares.answer(d) === 20, 'a request already under way still counts');
  want(c); want(e);
  check(calls.length === 4 && fares.size === 0, 'nothing is asked while the service is left alone');
  check((await fares.ask(c)) === null && calls.length === 4, 'not by the footer either (nothing, and not kept)');
  clock += 60_001;
  want(c); want(e);
  check(calls.length === 6 && calls[4].key === c && calls[5].key === e, 'afterwards the rows dropped ask again');
  calls[4].fail(new TypeError('Failed to fetch'));
  calls[5].answer(null);
  await settle();
  check(fares.answer(c) === undefined && fares.answer(e) === null, 'any other failure (offline, a timeout) is no answer too');
  clock += 30_001;

  // the footer and the row share the request
  const f = { id: 'f' }, g = { id: 'g' }, k = { id: 'k' };
  want(f);
  const footer = fares.ask(f);
  check(calls.length === 7 && calls[6].key === f, 'the footer of a journey whose row asked: the same request');
  // another list (or none): what the rows asked ends, unless the footer has it
  want(g); want(k);
  check(calls.length === 8 && fares.size === 3, 'g asked, k waits');
  fares.setList(null);
  check(calls[7].signal.aborted && !calls[6].signal.aborted, 'no list: the rows\' requests end, not the one the footer has');
  check(fares.size === 2, 'and what waited is dropped');
  calls[6].answer(43);
  check((await footer) === 43 && fares.answer(f) === 43, 'the footer gets its price');
  await settle();
  check(fares.answer(g) === undefined, 'an ended request is not kept');
  const before = calls.length;
  fares.ask(g);
  check(calls.length === before + 1 && !calls[before].signal.aborted, 'the footer of a journey whose row was ended asks anew');
  calls[before].answer(9);
  await settle();
  // keep: the journey whose details open keeps the row's request
  const list2 = {}, m = { id: 'm' }, n = { id: 'n' };
  fares.setList(list2);
  want(m, list2); want(n, list2);
  const [cm, cn] = calls.slice(-2);
  fares.setList(null, m);
  check(!cm.signal.aborted && cn.signal.aborted, 'the journey being opened keeps its request');
  cm.answer(12);
  await settle();
  check(fares.answer(m) === 12, 'and its answer is kept for the footer');
  check(done.includes('m') === false, 'a row of a list gone is not told');
  want({ id: 'x' }, list2);
  check(fares.size === 0, 'a row of a list no longer on screen asks nothing');

  // a row that went out of sight before its turn
  const list3 = {}, p = { id: 'p' }, q = { id: 'q' }, r = { id: 'r' };
  let rInSight = false;
  fares.setList(list3);
  want(p, list3); want(q, list3); want(r, list3, () => rInSight);
  const asked = calls.length;
  calls[asked - 1].answer(1);
  await settle();
  check(calls.length === asked, 'a row out of sight when its turn comes is not asked');
  rInSight = true;
  want(r, list3, () => rInSight);
  check(calls.length === asked + 1 && calls[asked].key === r, 'it asks when it is back in sight');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
