// ↖ beside a suggestion (src/app/search-fill.ts): what it puts in the search box. Offline; exit code 1 on any failure.
//
//   node tools/test_search_fill.mts
import { fillText, onStreet, placeOf, withPlace } from '../src/app/search-fill.ts';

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
check(fillText('Seestrasse 12/14/16', 'address', 'sees'), 'Seestrasse ', 'three numbers');
check(fillText('Dammweg 29,31', 'address', 'dammw'), 'Dammweg ', 'numbers with a comma');
check(fillText('Bahnhofstrasse 12a-c', 'address', 'bahnh'), 'Bahnhofstrasse ', 'a range of letters');
check(fillText('Seestrasse 12a/b', 'address', 'sees'), 'Seestrasse ', 'two letters');
check(fillText('Rue de Lyon 12quater', 'address', 'rue de l'), 'Rue de Lyon ', 'quater');
check(fillText('Rue de Lyon 12 bis', 'address', 'rue de l'), 'Rue de Lyon ', 'bis after a space');
check(fillText('Via S. Gottardo 2b', 'address', 'via s'), 'Via S. Gottardo ', 'a dot in the street');
check(fillText('D4 5', 'address', 'd4'), 'D4 ', 'a street ending in a digit');
check(fillText('Rue du 31-Décembre 5', 'address', 'rue du 31'), 'Rue du 31-Décembre ', 'the street\'s own number typed');
check(fillText('Rue du 31-Décembre 5', 'address', 'rue du 3'), 'Rue du 31-Décembre ', 'the start of the street\'s number typed');
check(fillText('Rue du 31-Décembre 5', 'address', 'rue du 31-décembre 3'), 'Rue du 31-Décembre 5 ', 'a house number typed after the street\'s own: kept as yours');

console.log('an address once a number is typed: all of it');
check(fillText('Kramgasse 12', 'address', 'kramgasse 1'), 'Kramgasse 12 ', 'the number refined');
check(fillText('Kramgasse 12', 'address', '3011 kram'), 'Kramgasse 12 ', 'a postcode typed');

console.log('an address without a number: as it is');
check(fillText('Kramgasse', 'address', 'kramg'), 'Kramgasse ', 'a street alone');
check(fillText('Rue du 1 Mai', 'address', 'rue du'), 'Rue du 1 Mai ', 'a street ending in a number and a word');
check(fillText('Route 12 Sud', 'address', 'route'), 'Route 12 Sud ', 'a road number and a word');
check(fillText('Avenue du 1er', 'address', 'avenue'), 'Avenue du 1er ', 'an ordinal');
check(fillText('12', 'address', ''), '12 ', 'nothing but a number');

console.log('anything else: the whole name');
check(fillText('Bern Bahnhof', 'station', 'bern b'), 'Bern Bahnhof ', 'a stop');
check(fillText('Migros Marktgasse 3', 'shop', 'migros'), 'Migros Marktgasse 3 ', 'a place whose name ends in a number keeps it');
check(fillText('Tram 9', 'other', 't'), 'Tram 9 ', 'another name with a number');
check(fillText('', 'address', 'kram'), 'kram', 'no name: the box as it was');

console.log('the town of the address ↖ filled from: its grey line, a postcode and a town');
check(String(placeOf('address', '8001 Zürich')), '8001 Zürich', 'an address\'s line');
check(String(placeOf('address', ' 3011  Bern ')), '3011 Bern', 'spaces');
check(String(placeOf('station', '8001 Zürich')), 'null', 'not an address');
check(String(placeOf('address', 'Museum · Zürich')), 'null', 'no postcode');
check(String(placeOf('address', undefined)), 'null', 'no line');

console.log('a house number after the filled street is looked for in that town; anything else as typed');
check(withPlace('Bahnhofstrasse 10', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofstrasse 10 8001 Zürich', 'a number');
check(withPlace('bahnhofstrasse 10a', 'Bahnhofstrasse ', '8001 Zürich'), 'bahnhofstrasse 10a 8001 Zürich', 'a letter, the case as typed');
check(withPlace('Bahnhofstrasse 10 b', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofstrasse 10 b 8001 Zürich', 'a letter after a space');
check(withPlace('Bahnhofstrasse ', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofstrasse ', 'nothing typed yet');
check(withPlace('Bahnhofstrasse 10 Bern', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofstrasse 10 Bern', 'a town of your own');
check(withPlace('Bahnhofplatz 1', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofplatz 1', 'another street');
check(withPlace('Bahnhofstrasse10', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofstrasse10 8001 Zürich', 'the space taken out');
check(withPlace('Bahnhofstrassen 1', 'Bahnhofstrasse ', '8001 Zürich'), 'Bahnhofstrassen 1', 'the street typed on');
check(String(onStreet('bahnhofstrasse 1', 'Bahnhofstrasse ')), 'true', 'still on the street');
check(String(onStreet('Bahnhofstr', 'Bahnhofstrasse ')), 'false', 'the street cut short: forgotten');
check(String(onStreet('', 'Bahnhofstrasse ')), 'false', 'the box cleared: forgotten');

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exit(1);
