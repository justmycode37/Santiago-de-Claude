// ↖ beside a suggestion (src/app/search-fill.ts): what it puts in the search box. Offline; exit code 1 on any failure.
//
//   node tools/test_search_fill.mts
import { fillText } from '../src/app/search-fill.ts';

let passed = 0, failed = 0;
const check = (got: string, want: string, what: string) => {
  const ok = got === want;
  if (ok) passed++; else failed++;
  console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}${ok ? '' : `: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`}`);
};

console.log('an address, no number typed yet: the street, for the number you want');
check(fillText('Kramgasse 12', 'address', 'kramg'), 'Kramgasse ', 'Kramgasse 12');
check(fillText('Kramgasse 12a', 'address', 'kramg'), 'Kramgasse ', 'a letter after the number');
check(fillText('Route de Berne 12bis', 'address', 'route de b'), 'Route de Berne ', 'bis');
check(fillText('Via Cantonale 3/5', 'address', 'via cant'), 'Via Cantonale ', 'two numbers');
check(fillText('Bahnhofstrasse 7-9', 'address', 'bahnhofs'), 'Bahnhofstrasse ', 'a range');
check(fillText('Bundesgasse 3.1', 'address', 'bundesg'), 'Bundesgasse ', 'a sub-number');
check(fillText('Avenue du 24-Janvier 3', 'address', 'avenue du'), 'Avenue du 24-Janvier ', 'a number in the street name stays');
check(fillText('  Kramgasse   12 ', 'address', 'k'), 'Kramgasse ', 'spaces as typed by no one');

console.log('an address once a number is typed: all of it');
check(fillText('Kramgasse 12', 'address', 'kramgasse 1'), 'Kramgasse 12 ', 'the number refined');
check(fillText('Kramgasse 12', 'address', '3011 kram'), 'Kramgasse 12 ', 'a postcode typed');

console.log('an address without a number: as it is');
check(fillText('Kramgasse', 'address', 'kramg'), 'Kramgasse ', 'a street alone');
check(fillText('12', 'address', ''), '12 ', 'nothing but a number');

console.log('anything else: the whole name');
check(fillText('Bern Bahnhof', 'station', 'bern b'), 'Bern Bahnhof ', 'a stop');
check(fillText('Migros Marktgasse 3', 'shop', 'migros'), 'Migros Marktgasse 3 ', 'a place whose name ends in a number keeps it');
check(fillText('Tram 9', 'other', 't'), 'Tram 9 ', 'another name with a number');
check(fillText('', 'address', 'kram'), 'kram', 'no name: the box as it was');

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exit(1);
