// The search's pull towards what is near you (src/app/search-rank.ts): small, never more than one place, not for an
// exact name, not for a list that is nearest first already. Offline; exit code 1 on any failure.
//
//   node tools/test_search_rank.mts
import { NEAR_PULL, nearPull, nudgeNearYou, onceEach } from '../src/app/search-rank.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const BERN: LngLat = [7.4391, 46.9488], ZURICH: LngLat = [8.5402, 47.3782], GENEVA: LngLat = [6.1424, 46.2102];
const near = (km: number): LngLat => [BERN[0], BERN[1] + km / 111.2];
const r = (title: string, lngLat: LngLat) => ({ title, lngLat });
const order = (l: { title: string }[]) => l.map((x) => x.title).join(', ');

console.log('the pull');
check(nearPull(0) === 0, 'nothing for here');
check(nearPull(1) < 0.25, `a km: ${nearPull(1).toFixed(3)} of a place`);
check(nearPull(10) < 0.75 && nearPull(10) > nearPull(1), `10 km: ${nearPull(10).toFixed(3)}`);
check(nearPull(500) === NEAR_PULL && NEAR_PULL > 1 && NEAR_PULL < 2, 'far: the whole pull, between one and two places');
check(nearPull(25) < 1, `within 25 km nothing is passed: ${nearPull(25).toFixed(3)}`);

console.log('the order');
const list = [r('Coop Zürich', ZURICH), r('Coop Bern', near(0.5)), r('Coop Genève', GENEVA), r('Coop Wankdorf', near(1))];
check(order(nudgeNearYou('coop', list, false, null)) === order(list), 'no position: as it was');
check(order(nudgeNearYou('coop', list, true, BERN)) === order(list), 'a list nearest first already: as it was');
const got = nudgeNearYou('coop', list, false, BERN);
check(order(got) === 'Coop Bern, Coop Zürich, Coop Wankdorf, Coop Genève', `from Bern: ${order(got)}`);
check(got.every((x, i) => Math.abs(list.indexOf(x) - i) <= 1), 'no result moves more than one place');
const exact = [r('Zürich HB', ZURICH), r('Zürich HB Sihlquai', near(0.2))];
check(order(nudgeNearYou('zürich hb', exact, false, BERN)) === 'Zürich HB, Zürich HB Sihlquai', 'an exact name keeps its place');
// "Bellevue" typed in Zürich: the village of that name by Geneva, first in the engine's list, gives way to the stop
// "Zürich, Bellevue" a km away; "Bern" typed in Zürich stays Bern (nothing near is named Bern)
const inZurich = (km: number): LngLat => [ZURICH[0], ZURICH[1] + km / 111.2];
const bellevue = [r('Bellevue', GENEVA), r('Zürich, Bellevue', inZurich(1.1)), r('Bellevue', inZurich(1))];
check(order(nudgeNearYou('Bellevue', bellevue, false, ZURICH)) === 'Zürich, Bellevue, Bellevue, Bellevue' && nudgeNearYou('Bellevue', bellevue, false, ZURICH)[1] === bellevue[0],
  'an exact name far away gives way to the same name much nearer');
const bern = [r('Bern', BERN), r('Bernstrasse', inZurich(0.5)), r('Bern Wankdorf', near(3))];
check(order(nudgeNearYou('Bern', bern, false, ZURICH)) === 'Bern, Bernstrasse, Bern Wankdorf', `"Bern" in Zürich stays Bern: ${order(nudgeNearYou('Bern', bern, false, ZURICH))}`);
const far3 = [r('A', GENEVA), r('B', ZURICH), r('C', near(1))];
check(order(nudgeNearYou('x', far3, false, BERN)) === 'A, C, B', `two far ones and a near one: ${order(nudgeNearYou('x', far3, false, BERN))}`);

console.log('a settlement listed twice');
const v = (name: string, detail: string, id: string) => ({ name, detail, id });
const twice = onceEach([v('Engelberg', 'Village · 6390', 'a'), v('Engelberg OW', 'Stop', 's'), v('Engelberg', 'Village · 6390', 'b')]);
check(twice.map((x) => x.id).join() === 'a,s', 'the second Engelberg village goes, the first stays');
check(onceEach([v('Coop', 'Supermarket · Bahnhofstrasse, Bern', '1'), v('Coop', 'Supermarket · Bahnhofstrasse, Bern', '2')]).length === 2, 'two shops of one name stay');
check(onceEach([v('Wil', 'Town · 9500', '1'), v('Wil', 'Village · 8196', '2')]).length === 2, 'two places of one name elsewhere stay');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
