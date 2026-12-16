// The crowding and the price a row of the list of journeys shows (src/journey-extras.ts): which ride is the busiest, in
// which class, what the price says (Half Fare, first class, an estimate), and the limiter that keeps the fare service's
// requests few. Pure functions, offline. Exit code 1 on any failure.
//
//   node tools/test_journey_extras.mts
import { busiestRide, callCrowd, crowdWord, estimate, limiter, priceText, rideCrowd, rowPrice, ticketMoney } from '../src/journey-extras.ts';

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

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
