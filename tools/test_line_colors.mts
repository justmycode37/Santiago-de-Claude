// Tests for the colours of the lines (src/line-colors.ts): a line the engine gives no colour has its brand's or its
// kind's, and whatever the colour, its badge can be read and its line seen on both themes; every colour of
// Switzerland's list (tools/line-colors.tsv, which tools/build-line-colors.mts writes
// and the engine reads: what it says of which line is tested there, kante_gtfs colours.rs) is among them. Offline;
// exit code 1 on any failure.
//
//   node tools/test_line_colors.mts
import { readFileSync } from 'node:fs';
import { colorsOf, contrast, fallbackColorOf } from '../src/line-colors.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const rgb = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
const hue = (hex: string) => {
  const [r, g, b] = rgb(hex);
  if (Math.max(r, g, b) - Math.min(r, g, b) < 30) return Math.max(r, g, b) < 90 ? 'black' : Math.min(r, g, b) > 200 ? 'white' : 'grey';
  if (r > 180 && g < 90 && b < 90) return 'red';
  return 'other';
};

console.log('lines without one');
const plain = fallbackColorOf('Nobody AG', 'plain'), sbb = fallbackColorOf('Schweizerische Bundesbahnen SBB', 'sbb');
check(hue(plain.bg) === 'grey', `an unknown line is grey (${plain.bg})`);
check(hue(sbb.bg) === 'red' && sbb.fg === '#FFFFFF', `a long-distance train is red with white text (${sbb.bg})`);
check(fallbackColorOf(null, 'plain') === plain && fallbackColorOf('', 'plain') === plain, 'no operator: grey');
const ice = fallbackColorOf('DB Fernverkehr AG', 'sbb'), rj = fallbackColorOf('Österreichische Bundesbahnen', 'sbb');
check(ice.bg === '#EC0016' && rj.bg === '#E2002A', `Germany's and Austria's railways' long-distance trains are their own red (${ice.bg}, ${rj.bg})`);
check(fallbackColorOf('DB Regio AG Bayern', 'plain') === plain, 'a DB S-Bahn line without a colour stays grey');
check(fallbackColorOf('FlixTrain-de', 'plain').bg === '#73D700' && fallbackColorOf('WESTbahn', 'sbb').bg === '#008FC8', 'FlixTrain and WESTbahn are in their brands\' colours');
check(fallbackColorOf('Schweizerische Bundesbahnen SBB', 'sbb') === sbb && fallbackColorOf('Dbus AG', 'sbb') === sbb, 'SBB stays SBB red; a name starting "Db…" is no DB');

console.log('every colour can be read and seen');
const NIGHT = '#16191E';
// Switzerland's list: packed per operator (operator<TAB>number=colour[@places][|…]…)
const lines = readFileSync(new URL('./line-colors.tsv', import.meta.url), 'utf8').split('\n')
  .filter((l) => l && !l.startsWith('#')).map((l) => l.replace(/\r$/, '').split('\t'));
const rows = lines.flatMap(([op, ...items]) => items.flatMap((it) => {
  const eq = it.indexOf('=');
  if (eq <= 0) return [[op, it]];
  const ref = it.slice(0, eq), spec = it.slice(eq + 1);
  return spec.split('|').map((alt) => {
    const at = alt.indexOf('@');
    return at >= 0 ? [op, ref, alt.slice(0, at), alt.slice(at + 1)] : [op, ref, alt];
  });
}));
const all = new Set(rows.map((r) => r[2]));
check(all.size > 200, `the list has colours (${all.size} different ones, ${new Set(rows.map((r) => r[0])).size} operators)`);
check([...all].every((v) => /^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(v)), 'each is "RRGGBB" or "RRGGBB TTTTTT"');
check(lines.every((l) => l.length >= 2) && rows.every((r) => r.length === 3 || (r.length === 4 && r[3].split(';').every(Boolean))), 'each row is operator, number, colour and maybe where it goes');
check(rows.every((r) => r[0] === r[0].toLowerCase().trim()), 'operators are in lower case');
const colours = [...all].map((v) => { const [bg, text] = v.split(' '); return colorsOf('#' + bg, text ? '#' + text : null); });
colours.push(colorsOf('#FFFFFF'), colorsOf('#000000'), colorsOf('#FFFF00'), colorsOf('#16191E'), plain, sbb);
const worst = (f: (c: typeof colours[number]) => number) => colours.reduce((m, c) => Math.min(m, f(c)), Infinity);
check(worst((c) => contrast(c.bg, c.fg)) >= 3, `a badge's text stands out from it (least: ${worst((c) => contrast(c.bg, c.fg)).toFixed(2)})`);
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
