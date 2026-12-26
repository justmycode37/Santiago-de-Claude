// The new look's switch (?look=13) and its frame: without the switch nothing of it is there; pages, sizes, the room for
// the map, the colours in one place, and an author and licence for each photo.
//   node tools/test_look.mts
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { inlineScript } from '../scripts/build.mts';
import { readLook } from '../src/shell/look.ts';
import { contentLeft, foldsAtFirst, isBusy, pageOf, shownPage, sizeOf, spaceOf } from '../src/shell/pages.ts';
import { BESIDE, STEP, parts, reaches, share } from '../src/shell/menu-veil.ts';
import { inMinutes, planIsOld } from '../src/shell/now-times.ts';
import { isWinter, nearestIdeas } from '../src/explore/ideas.ts';
import { PHOTOS } from '../src/explore/photos.ts';
import { ROOT, assert, deepEq, eq, finish, group, memStorage, test } from './test-util.mts';
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8');

group('The switch');
test('readLook: only ?look=13 turns it on, it is remembered, ?look=old goes back, no link carries it', () => {
  deepEq(readLook('', null), { on: false, search: '' });
  deepEq(readLook('?walk=zurich-hb', null), { on: false, search: '?walk=zurich-hb' });
  deepEq(readLook('?look=13', null), { on: true, keep: '13', search: '' });
  deepEq(readLook('?a=1&look=13&b=%20x', null), { on: true, keep: '13', search: '?a=1&b=%20x' });
  deepEq(readLook('', '13'), { on: true, search: '' });
  deepEq(readLook('?look=old', '13'), { on: false, keep: '', search: '' });
  deepEq(readLook('?look=12&a', '13'), { on: true, search: '?look=12&a' });
  deepEq(readLook('?outlook=13', null), { on: false, search: '?outlook=13' });
});
const code = inlineScript(true, 'src/inline/look.ts', {});
function open(search: string, storage: ReturnType<typeof memStorage> | null) {
  const added: Record<string, unknown>[] = [], replaced: string[] = [], dataset: Record<string, string> = {};
  vm.runInNewContext(code, {
    location: { search, pathname: '/app/', hash: '#go=home' }, history: { state: null, replaceState: (_s: unknown, _t: string, url: string) => replaced.push(url) },
    get localStorage() { if (!storage) throw new Error('blocked'); return storage; },
    document: { documentElement: { dataset }, createElement: () => ({ setAttribute() {} }), head: { append: (el: Record<string, unknown>) => added.push(el) } },
  });
  return { look: dataset.look, css: added.map((el) => el.href), replaced };
}
test('src/inline/look.ts: without the switch the page is the one before: no attribute, no stylesheet, the address as it was', () => {
  const storage = memStorage(), none = { look: undefined, css: [], replaced: [] };
  deepEq(open('', storage), none);
  deepEq(open('', null), none);
  deepEq(open('?look=13', storage), { look: '13', css: ['shell.css'], replaced: ['/app/#go=home'] });
  eq(storage.getItem('look'), '13');
  deepEq(open('', storage), { look: '13', css: ['shell.css'], replaced: [] });
  deepEq(open('?look=old', storage), { ...none, replaced: ['/app/#go=home'] });
  eq(storage.getItem('look'), null);
  deepEq(open('', storage), none);
  eq(open('?look=13', null).look, '13', 'storage blocked: for this visit');
});
test('the page itself names nothing of the new look but the switch, and main.ts starts the frame only with it', () => {
  const html = read('index.html');
  assert(!/data-look|shell\.css|look-shell/.test(html), 'index.html');
  assert(/look13 \? undefined : home\.start\(\)/.test(read('src/main.ts')) && /if \(look13\) load\(import\.meta\.url, \(\) => import\('\.\/shell\/frame\.ts'\)\)/.test(read('src/main.ts')), 'main.ts');
});
test('shell.css: each rule needs the switch, and the colours are in the first blocks only', () => {
  const css = read('shell.css').replace(/\/\*[\s\S]*?\*\//g, ''), selectors = [...css.matchAll(/(?:^|[{}])\s*([^{}@]+)\{/g)].map((m) => m[1].trim());
  assert(selectors.length > 100, 'read');
  for (const s of selectors) {
    // (commas inside :is() do not part selectors)
    let depth = 0, one = '';
    const parts: string[] = [];
    for (const c of s) (depth += c === '(' ? 1 : c === ')' ? -1 : 0, c === ',' && !depth ? (parts.push(one), (one = '')) : (one += c));
    for (const p of [...parts, one]) assert(p.trim().startsWith(':root[data-look]'), p.trim());
  }
  const rest = css.slice(css.indexOf('--navy:'));
  deepEq([...new Set(rest.match(/#[0-9a-fA-F]{3,8}\b/g))].filter((c) => !['#FFFFFF', '#000'].includes(c)), [], 'white on photos and masks apart, no colour below the blocks');
});

group('The frame');
test('sizes, pages and the room they leave of the map', () => {
  deepEq([390, 699, 700, 999, 1000, 1440].map(sizeOf), ['phone', 'phone', 'between', 'between', 'desktop', 'desktop']);
  deepEq(['map', 'explore', 'now', 'trips', undefined].map(pageOf), ['map', 'explore', 'now', 'now', 'now']);
  deepEq(spaceOf('desktop', 'now'), { sheet: 684, side: 720, foot: 0 });
  deepEq(spaceOf('desktop', 'map'), { sheet: 684, side: 300, foot: 0 });
  deepEq(spaceOf('desktop', 'now', true), { sheet: 508, side: 544, foot: 0 });
  deepEq(spaceOf('desktop', 'map', true), { sheet: 508, side: 48, foot: 0 });
  deepEq([1000, 1083, 1084, 1440].map(foldsAtFirst), [true, true, false, false]);
  const css = read('shell.css');
  for (const [folded, side] of [[false, 'open'], [true, 'folded']] as const) assert(css.includes(`[data-look][data-sidebar="${side}"] { --content-left: ${contentLeft('desktop', folded)}px; }`), side);
  deepEq(spaceOf('phone', 'map'), { sheet: 444, side: 48, foot: 160 });
});
test("the menu's blur: strong at the left whole, as far as the words reach, and gone where the page beside it begins", () => {
  const words = [{ right: 165, top: 90, bottom: 110 }, { right: 120, top: 300, bottom: 320 }], rows = reaches(150, words, BESIDE);
  for (const w of words) assert(share(w.right - 25, rows[Math.floor((w.top + w.bottom) / 2 / STEP)], BESIDE) > 0.9, 'under the words');
  assert(rows.every((r) => share(0, r, BESIDE) === 1 && share(280, r, BESIDE) === 0), 'at the edge all of it, beside it nothing');
  assert(rows.every((r, i) => !i || Math.abs(r - rows[i - 1]) < 6), 'a calm contour');
  deepEq([parts(1), parts(0)], [[1, 1], [0, 0]]);
});
test('a page steps aside for a journey or the search, and on a phone for a card on the map', () => {
  const body = (...classes: string[]) => ({ matches: (s: string) => classes.some((c) => s.split(',').includes('.' + c)) }) as unknown as Element;
  eq(isBusy(body(), null, 'phone'), false);
  eq(isBusy(body('journey-mode'), 'plan', 'desktop'), true);
  eq(isBusy(body('searching'), 'search', 'phone'), true);
  eq(isBusy(body(), 'pins', 'phone'), true);
  eq(isBusy(body(), 'pins', 'desktop'), false);
  deepEq([shownPage('now', 'popup', 'phone'), shownPage('now', 'popup', 'desktop'), shownPage('now', 'page', 'phone'), shownPage('explore', null, 'phone')], ['map', 'now', 'now', 'explore']);
  eq(isBusy(body(), 'page', 'phone'), false);
});
test('Now: the minutes, and when a plan is asked again', () => {
  const at: LngLat = [7.44, 46.95], now = 1_000_000, clock = () => '17:11', plan = { at: 0, from: at, best: { t0: now + 60_000 } };
  deepEq([20_000, 5 * 60_000, 59 * 60_000, 60 * 60_000].map((d) => inMinutes(now + d, now, clock)), ['Now', '5 min', '59 min', '17:11']);
  eq(planIsOld(undefined, at, now, 0), true);
  eq(planIsOld(plan, at, now, 60_000), false);
  eq(planIsOld(plan, at, now, 121_000), true);
  eq(planIsOld(plan, [7.45, 46.95], now, 1000), true);
  eq(planIsOld({ ...plan, best: { t0: now - 40_000 } }, at, now, 20_000), true);
  eq(planIsOld({ ...plan, best: { t0: now - 40_000 } }, at, now, 5000), false, 'not at every tick');
});

group('Explore');
test('the season, the nearest first, and an author, a licence and the files of each photo', () => {
  deepEq(['2026-12-26', '2026-04-10', '2026-07-01', '2026-10-31'].map((d) => isWinter(Date.parse(d + 'T12:00Z'))), [true, true, false, false]);
  deepEq(nearestIdeas([['a', '', 47.4, 8.5], ['b', '', 46.95, 7.44], ['c', '', 46.2, 6.1]], [7.4, 46.9], 2).map(({ x }) => x[0]), ['b', 'a']);
  for (const [name, p] of Object.entries(PHOTOS)) {
    assert(p.author && /^(CC0|CC BY(-SA)? \d\.0)/.test(p.licence) && p.source.startsWith('https://commons.wikimedia.org/') && /^https:\/\/creativecommons\.org\//.test(p.licenceURL), name);
    for (const w of p.widths) for (const ext of ['avif', 'jpg']) assert(fs.existsSync(path.join(ROOT, `explore/${name}-${w}.${ext}`)), `${name}-${w}.${ext}`);
  }
  for (const kind of ['ski', 'mtb', 'hikes', 'trips']) {
    const list = JSON.parse(read(`explore/${kind}.json`)) as unknown[][];
    assert(list.length > 20 && list.every((x) => x.length === 4 && x[0] && (x[2] as number) > 45 && (x[2] as number) < 48.5 && (x[3] as number) > 5 && (x[3] as number) < 11), kind);
  }
});
finish('look');
