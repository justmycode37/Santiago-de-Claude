// The new look's journey (?look=13): its place beside the app's own sheet, heights, the way on the map, a line's colour, the calendar file, its styles.
//   node tools/test_look_trip.mts
import fs from 'node:fs';
import path from 'node:path';
import type * as maplibregl from 'maplibre-gl';
import { calmRoute, calmSigns, walkInk } from '../src/app/route13.ts';
import { lineColorOf } from '../src/line-colors.ts';
import { calendarFile, fold } from '../src/shell/trip-calendar.ts';
import { tripHeights } from '../src/shell/trip-heights.ts';
import { TRIP } from '../src/shell/trip-seam.ts';
import { ROOT, assert, deepEq, eq, finish, group, test } from './test-util.mts';
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8');
const all = (dir: string): string[] => fs.readdirSync(path.join(ROOT, dir), { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? all(`${dir}/${e.name}`) : e.name.endsWith('.ts') ? [`${dir}/${e.name}`] : []));

group('Beside the app');
test('without the switch nothing of it is there: the seam is empty, and only the shell loads the page and its style', () => {
  eq(TRIP.look, null);
  const own = /from '(?:\.\.?\/)+(?:shell\/)?trip(?:-foot|-calendar|-heights)?\.ts'/;
  deepEq(all('src').filter((f) => !f.startsWith('src/shell/') && own.test(read(f))), []);
  deepEq(all('src').filter((f) => read(f).includes('trip.css')), ['src/shell/trip.ts']);
});

group('The sheet');
test('it stops half way and at the top; followed, half way is the lowest', () => {
  const p = { full: 71, mid: 500, low: 760 };
  deepEq(tripHeights(p, 874, false), { full: 71, mid: 444, low: 760 });
  deepEq(tripHeights(p, 874, true), { full: 71, mid: 444, low: 444 });
  // A short screen: the step still shows, and there is always something to pull
  deepEq(tripHeights({ full: 60, mid: 100, low: 200 }, 360, true), { full: 60, mid: 120, low: 120 });
  assert(tripHeights({ full: 60, mid: 70, low: 80 }, 200, true).low >= 120, 'clear of the top');
});

group('On the map');
const layer = (id: string, paint = {}) => ({ id, type: 'line', source: 'route', paint: { 'line-opacity': 0.7, ...paint }, filter: ['==', ['get', 'kind'], 'walk'] }) as unknown as maplibregl.LayerSpecification;
test('a walk is dots of one grey, a ride keeps its colour; every layer keeps its id, place and strength', () => {
  const below = ['route-ride-casing', 'route-ride', 'route-depth-1', 'route-walk-casing', 'route-walk'].map((id) => layer(id, id === 'route-ride' ? { 'line-color': '#123456' } : {})), above = [layer('route-stops')];
  for (const dark of [false, true]) {
    const calm = calmRoute({ below, above }, dark), by = (id: string) => calm.below.find((l) => l.id === id) as maplibregl.LineLayerSpecification;
    deepEq([calm.below.map((l) => l.id), calm.above.map((l) => l.id)], [below.map((l) => l.id), above.map((l) => l.id)]);
    eq(by('route-walk').paint!['line-color'], walkInk(dark));
    eq(by('route-ride').paint!['line-color'], '#123456');
    eq(by('route-walk').paint!['line-opacity'], 0.7);
    deepEq(by('route-walk-casing').filter, by('route-depth-1').filter, 'neither is drawn');
  }
});
test('the signs of the way are drawn anew under their old names', () => {
  const draw: Record<string, never> = {}, none = () => { throw new Error('not yet'); };
  calmSigns(draw, { makeSprite: none, pill: none, disc: none, stroke: none, drawText: none, textW: none, FONT: 'x' });
  deepEq(Object.keys(draw).sort(), ['arr', 'lv', 'sg']);
  for (const k of Object.keys(draw)) assert(new RegExp(`^  ${k}: \\(`, 'm').test(read('src/app/overlays.ts')), k);
});
test('a line without a colour of its own is petrol in the new look, and only there', () => {
  deepEq([lineColorOf('x', ['1'], 'calm').bg, lineColorOf('x', ['1'], 'calm').dline], ['#176B87', '#65B5CE']);
  eq(lineColorOf('x', ['1'], 'sbb').bg, '#EB0000');
  assert(read('src/app/journey-steps.ts').includes("lookIs13() ? 'calm' :"), 'only with the switch');
});

group('In the calendar');
test('one entry in UTC with its text made safe; long lines go on after a space and no character is cut', () => {
  const file = calendarFile({ title: 'Bern → Zürich; HB, 1', start: Date.UTC(2026, 11, 28, 8, 33), end: Date.UTC(2026, 11, 28, 9, 57), place: 'Bern', notes: `a\nb\\c ${'ü'.repeat(80)}`, url: 'https://x.test/#r=1', id: '1@santiago', made: 0 });
  assert(file.includes('DTSTART:20261228T083300Z\r\nDTEND:20261228T095700Z\r\n'), 'times');
  assert(file.includes('SUMMARY:Bern → Zürich\\; HB\\, 1\r\n'), 'title');
  assert(file.includes('DESCRIPTION:a\\nb\\\\c '), 'notes');
  for (const l of file.split('\r\n')) assert(new TextEncoder().encode(l).length <= 75, l);
  eq(fold('ü'.repeat(80)).replace(/\r\n /g, ''), 'ü'.repeat(80));
});

group('The styles');
/** A rule's selectors, parted at the commas outside brackets. */
function parts(sel: string) {
  const out = [''];
  let depth = 0;
  for (const c of sel) ((depth += c === '(' ? 1 : c === ')' ? -1 : 0), c === ',' && !depth ? out.push('') : (out[out.length - 1] += c));
  return out;
}
test('trip.css: every rule belongs to the look, colours come from shell.css', () => {
  const css = read('trip.css').replace(/\/\*[\s\S]*?\*\//g, '').replace(/url\("[^"]*"\)/g, 'url()');
  for (const [, sel] of css.matchAll(/(?:^|[{}])\s*([^{}@]+)\{/g)) for (const one of parts(sel)) assert(one.trim().startsWith(':root[data-look]'), one.trim());
  const plain = [...css.matchAll(/#[0-9a-f]{3,8}\b(?=[^{}]*[;}])/gi)].map((m) => m[0].toUpperCase()).filter((c) => !['#FFFFFF', '#000'].includes(c));
  deepEq(plain, [], 'colours of its own');
});
test('each new text is in all three languages', () => {
  const texts = ['Show on the map', 'Back', 'Start journey', 'Starts at {1}', 'Next at {1}', 'Other journeys', 'Find another way', 'Add to calendar', 'Recenter', 'Stop following', 'Show full journey', 'You have arrived', 'Join this trip', 'More journey options'];
  for (const l of ['de', 'fr', 'it']) { const d = JSON.parse(read(`src/i18n/${l}.json`)) as Record<string, string>; deepEq(texts.filter((t) => !d[t]), [], l); }
});
finish('look_trip');
