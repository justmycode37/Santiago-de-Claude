// Tests for the colours of the lines (src/line-colors.ts, with the table tools/build-line-colors.mts builds): a
// line has the colour it is known by, one without has its kind's, and whatever the colour, its badge can be read
// and its line seen on both themes. Offline; exit code 1 on any failure.
//
//   node tools/test_line_colors.mts
import { colorsOf, contrast, lineColorOf, routeColors } from '../src/line-colors.ts';
import { LINE_COLOR_DATA } from '../src/line-color-data.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const rgb = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
// the table is built again now and then, and a mapper may have picked another shade: the hue is what is tested
const hue = (hex: string) => {
  const [r, g, b] = rgb(hex);
  if (Math.max(r, g, b) - Math.min(r, g, b) < 30) return Math.max(r, g, b) < 90 ? 'black' : Math.min(r, g, b) > 200 ? 'white' : 'grey';
  if (r > 200 && g > 150 && b < 110) return 'yellow';
  if (r > 180 && g < 90 && b < 90) return 'red';
  if (b > 150 && r < 80) return 'blue';
  if (r > 180 && b > 100 && g < 150) return 'pink';
  return 'other';
};

console.log('lines known by a colour');
const BERN = 'Städtische Verkehrsbetriebe Bern', ZURICH = 'Verkehrsbetriebe Zürich', GLATTAL = 'Verkehrsbetriebe Glattal';
const tram = (op: string, n: string) => lineColorOf(op, ['T' + n, n], 'plain');
check(hue(tram(BERN, '9').bg) === 'yellow', `Bern's tram 9 is yellow (${tram(BERN, '9').bg})`);
check(hue(tram(BERN, '6').bg) === 'blue', `Bern's tram 6 is blue (${tram(BERN, '6').bg})`);
check(hue(tram(BERN, '7').bg) === 'red', `Bern's tram 7 is red (${tram(BERN, '7').bg})`);
check(hue(tram(BERN, '8').bg) === 'pink', `Bern's tram 8 is pink (${tram(BERN, '8').bg})`);
check(hue(tram(ZURICH, '10').bg) === 'pink', `Zürich's tram 10 is pink (${tram(ZURICH, '10').bg})`);
check(hue(tram(ZURICH, '7').bg) === 'black', `Zürich's tram 7 is black (${tram(ZURICH, '7').bg})`);
check(hue(tram(ZURICH, '13').bg) === 'yellow', 'Zürich tram 13 is yellow');
for (const n of '2 3 4 5 6 7 8 9 10 11 12 13 14 15 17'.split(' ')) {
  const current = tram(n === '12' ? GLATTAL : ZURICH, n);
  check(current !== tram('', n) && current === tram(ZURICH + ' INFO+', n), `tram ${n} keeps its colour across the Zürich timetable change`);
}
const six = tram(ZURICH, '6');
check(['T 6', 'Tram 06', 'M6'].every(ref => lineColorOf(ZURICH, [ref], 'plain') === six), 'Zürich tram references with the mode included retain their colour');
check(six.bg === '#D89D3E' && six.line === six.bg && six.dline === six.bg && contrast(six.bg, six.fg) >= 4.5,
  'ETH/Universitätsspital to Voltastrasse: tram 6 is orange on the badge and both maps');
check(tram(BERN, '9').bg !== tram(ZURICH, '9').bg, 'the 9 of Bern is not the 9 of Zürich');
check(tram('  städtische verkehrsbetriebe BERN ', '09').bg === tram(BERN, '9').bg, 'the operator and the number are read whatever their case, spaces and leading zeros');
check(lineColorOf('BLS AG (bls)', ['S1', '1'], 'plain').bg !== lineColorOf(null, [], 'plain').bg, 'an S-Bahn line by its name with the category ("S1")');
check(hue(lineColorOf('PostAuto AG', ['B99999', '99999'], 'plain').bg) === 'yellow', 'a PostAuto line the table does not list is yellow like the others');

console.log('lines only the operators\' own plans have');
const bus = (op: string, n: string) => lineColorOf(op, ['B' + n, n], 'plain');
check(bus(ZURICH, '32') !== bus('', '32') && hue(bus(ZURICH, '70').bg) === 'white', 'Zürich buses keep their colours');
check(bus(ZURICH, '8') === bus('', '8') && bus(GLATTAL, '12') === bus('', '12'), 'a bus does not inherit a tram colour from another operator');
check(bus(ZURICH, '31').bg === '#' + LINE_COLOR_DATA[ZURICH.toLowerCase()]['31'], 'Zürich bus 31 retains its own colour');
const LUZERN = 'Verkehrsbetriebe Luzern AG';
check(bus(BERN, '19').bg === bus(BERN, '20').bg && bus(BERN, '19') !== bus('Nobody AG', '1'), `Bern's bus 19 has the colour of the 20 it shares its way with (${bus(BERN, '19').bg})`);
check(hue(bus(LUZERN, '1').bg) === 'red', `Luzern's bus 1 is red (${bus(LUZERN, '1').bg})`);
check(hue(bus('Autolinee FART', '3').bg) === 'yellow', `Locarno's bus 3 is yellow (${bus('Autolinee FART', '3').bg})`);
check(bus('STI Bus AG', '1') !== bus('Nobody AG', '1') && bus('Bus und Service AG (Chur)', '3') !== bus('Nobody AG', '1'), 'Thun and Chur have colours');
check(bus(BERN, 'M71').fg !== '#FFFFFF' && bus(BERN, 'M71').fg !== '#14161A', `a Moonliner has its own dark text on pale yellow (${bus(BERN, 'M71').bg}, ${bus(BERN, 'M71').fg})`);

console.log('lines an operator runs under one number');
const SBB = 'Schweizerische Bundesbahnen SBB';
const s3 = (to?: string) => lineColorOf(SBB, ['S3', '3'], 'plain', to);
check(s3('Wetzikon ZH') !== s3('Laufen') && s3('Laufen') !== s3('Brunnen') && s3('Brunnen') !== s3('Wetzikon ZH'), `the S3 of Zürich, of Basel and of Luzern each have their colour (${s3('Wetzikon ZH').bg}, ${s3('Laufen').bg}, ${s3('Brunnen').bg})`);
check(s3('Wetzikon ZH') === s3('Bülach') && s3('Laufen') === s3('Olten'), 'both ways of a line are the same line');
check(hue(s3().bg) === 'grey' && hue(s3('Nowhere').bg) === 'grey', 'a ride that does not say where it goes, or goes where none of them does, has none');
check(s3('Nowhere | Laufen') === s3('Laufen'), 'a train that divides is known by either of its ends');
check(lineColorOf(BERN, ['T9', '9'], 'plain', 'Wabern, Tram-Endstation') === tram(BERN, '9'), 'where it goes changes nothing for a line that is the only one of its number');

console.log('lines without one');
const plain = lineColorOf('Nobody AG', ['B1', '1'], 'plain'), sbb = lineColorOf('Schweizerische Bundesbahnen SBB', [], 'sbb');
check(hue(plain.bg) === 'grey', `an unknown line is grey (${plain.bg})`);
check(hue(sbb.bg) === 'red' && sbb.fg === '#FFFFFF', `a long-distance train is red with white text (${sbb.bg})`);
check(lineColorOf(BERN, ['T999', '999'], 'plain') === plain, 'a known operator\'s unknown line is grey too');
check(lineColorOf(null, ['9'], 'plain') === plain && lineColorOf('', [], 'plain') === plain, 'no operator: grey');

console.log('every colour can be read and seen');
const NIGHT = '#16191E';
const all = new Set<string>();
let places = 0;
for (const of of Object.values(LINE_COLOR_DATA)) for (const v of Object.values(of)) {
  // "COLOUR@place;place|COLOUR@…": the lines of a number, each with where it goes
  for (const line of v.split('|')) { const [colour, to] = line.split('@'); all.add(colour); if (line.includes('@')) places += to ? to.split(';').filter(Boolean).length : -1e9; }
}
check(all.size > 200, `the table has colours (${all.size} different ones, ${Object.keys(LINE_COLOR_DATA).length} operators)`);
check([...all].every((v) => /^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(v)), 'each is "RRGGBB" or "RRGGBB TTTTTT"');
check(places > 0, `each line of a number with several goes somewhere (${places} places)`);
check(Object.keys(LINE_COLOR_DATA).every((op) => op === op.toLowerCase().trim()), 'operators are in lower case');
const colours = [...all].map((v) => { const [bg, text] = v.split(' '); return colorsOf('#' + bg, text ? '#' + text : null); });
colours.push(colorsOf('#FFFFFF'), colorsOf('#000000'), colorsOf('#FFFF00'), colorsOf('#16191E'), plain, sbb);
const worst = (f: (c: typeof colours[number]) => number) => colours.reduce((m, c) => Math.min(m, f(c)), Infinity);
check(worst(c => contrast(c.bg, routeColors(c.bg).edge)) >= 3, 'every route contrasts with its light map outline');
check(worst(c => contrast(c.bg, routeColors(c.bg).dedge)) >= 3, 'every route contrasts with its dark map outline');
const seven = routeColors(tram(ZURICH, '7').bg);
check(seven.color === '#000000' && contrast(seven.dedge, NIGHT) > 10, 'Zürich tram 7 stays black with a bright outline at night');
check(worst((c) => contrast(c.bg, c.fg)) >= 4.5, `a badge's text stands out from it (least: ${worst((c) => contrast(c.bg, c.fg)).toFixed(2)})`);
check(worst((c) => contrast(c.line, '#FFFFFF')) >= 1.25, `a line is seen on the light theme (least: ${worst((c) => contrast(c.line, '#FFFFFF')).toFixed(2)})`);
check(worst((c) => contrast(c.dline, NIGHT)) >= 2, `…and on the dark one (least: ${worst((c) => contrast(c.dline, NIGHT)).toFixed(2)})`);
check(colours.every((c) => contrast(c.bg, '#FFFFFF') >= 1.25 || !!c.edge), 'a badge as light as the page has an outline');
check(colours.every((c) => contrast(c.bg, NIGHT) >= 1.6 || !!c.dedge), 'a badge as dark as the dark page has an outline');
const white = colorsOf('#FFFFFF'), black = colorsOf('#000000'), yellow = colorsOf('#FDC210');
check(white.fg === '#14161A' && white.line === '#14161A' && white.dline === '#FFFFFF' && !!white.edge && !white.dedge, 'a white line: dark text, drawn dark on light and white on dark, outlined on light');
check(black.fg === '#FFFFFF' && black.line === '#000000' && black.dline === '#FFFFFF' && !black.edge && !!black.dedge, 'a black line: white text, drawn white on dark, outlined on dark');
check(yellow.line === '#FDC210' && yellow.dline === '#FDC210' && yellow.fg === '#14161A' && !yellow.edge && !yellow.dedge, 'a yellow line is yellow everywhere, with dark text');
check(colorsOf('#FFF9D1', '#370033').fg === '#370033' && colorsOf('#FFF9D1', '#FFFFFF').fg === '#14161A', 'a line\'s own text colour is used when it can be read on it');

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
