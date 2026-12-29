// The new look's search, timetable and keys (apps/web/src/shell/search-*.ts, keys.ts, search13.css): what a key does, the arrows in the list,
// what a connection says of when to leave, the pins' drawing, and that no rule of the stylesheet reaches the page without the switch.
//   node apps/web/tests/test_look_search.mts
import fs from 'node:fs';
import path from 'node:path';
import { ROOT, WEB, assert, deepEq, eq, finish, group, test } from './test-util.mts';
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8');
// (these files are parts of the page: their pure functions are taken out of the source, without the page)
const cut = async <T,>(file: string, from: RegExp, names: string, before = ''): Promise<T> => {
  const found = [...fs.readFileSync(path.join(WEB, file), 'utf8').matchAll(from)].map((m) => m[0]).join('\n');
  const { stripTypeScriptTypes } = await import('node:module');
  return new Function(`${before}\n${stripTypeScriptTypes(found.replace(/^export /gm, ''))}\nreturn ${names};`)() as T;
};

group('Keys');
const { keyAct } = await cut<{ keyAct: (e: object) => unknown }>(
  'src/shell/keys.ts',
  /^export function keyAct[\s\S]*?^}/gm,
  '{ keyAct }',
  "const PAGES = ['now', 'map', 'explore'];",
);
test('keyAct: / ? 1 2 3, the arrows and Escape; nothing with ⌘, Ctrl or Alt, which are the browser’s', () => {
  deepEq(keyAct({ key: '/' }), { do: 'search' });
  deepEq(keyAct({ key: '?' }), { do: 'help' });
  deepEq(
    ['1', '2', '3'].map((key) => keyAct({ key })),
    ['now', 'map', 'explore'].map((page) => ({ do: 'page', page })),
  );
  deepEq(keyAct({ key: 'ArrowDown' }), { do: 'move', step: 1 });
  deepEq(keyAct({ key: 'ArrowUp' }), { do: 'move', step: -1 });
  deepEq(keyAct({ key: 'Escape' }), { do: 'back' });
  for (const key of ['0', '4', 'a', ' ', 'Enter', 'Tab']) eq(keyAct({ key }), null, key);
  for (const mod of ['metaKey', 'ctrlKey', 'altKey']) eq(keyAct({ key: '1', [mod]: true }), null, mod);
});
const { nextPick } = await cut<{ nextPick: (count: number, at: number, step: 1 | -1) => number }>(
  'src/shell/search-page.ts',
  /^export const nextPick[\s\S]*?;$/gm,
  '{ nextPick }',
);
test('nextPick: from the field into the list at either end, and out of it into the field again', () => {
  deepEq([nextPick(3, -1, 1), nextPick(3, 0, 1), nextPick(3, 2, 1)], [0, 1, -1]);
  deepEq([nextPick(3, -1, -1), nextPick(3, 1, -1), nextPick(3, 0, -1)], [2, 0, -1]);
  deepEq([nextPick(0, -1, 1), nextPick(0, -1, -1)], [-1, -1]);
});

group('A connection');
const { rowState } = await cut<{ rowState: (o: object) => { text: string; kind: string } }>(
  'src/shell/search-row.ts',
  /^export function rowState[\s\S]*?^}/gm,
  '{ rowState }',
);
test('rowState: cancelled before all, then on board, then when to leave; far ahead nothing', () => {
  const o = { cancelled: false, aboard: false, secs: 300, phrase: 'Leave in 5 min' };
  deepEq(rowState(o), { text: 'Leave in 5 min', kind: 'soon' });
  deepEq(rowState({ ...o, secs: -200, phrase: 'Left 3 min ago' }), { text: 'Left 3 min ago', kind: 'gone' });
  deepEq(rowState({ ...o, secs: 7200, phrase: '' }), { text: '', kind: '' });
  deepEq(rowState({ ...o, cancelled: true, aboard: true }), { text: 'Cancelled', kind: 'cancelled' });
  deepEq(rowState({ ...o, aboard: true, secs: -900 }), { text: 'On board', kind: 'soon' });
});
const { pinPath } = await cut<{ pinPath: (w: number, h: number) => string }>(
  'src/shell/search-art.ts',
  /^const n = .*$|^export function pinPath[\s\S]*?^}/gm,
  '{ pinPath }',
);
test('pinPath: as wide and as high as asked, its point in the middle at the foot', () => {
  for (const [w, h] of [
    [17, 22],
    [18, 24],
  ]) {
    const path = pinPath(w, h);
    assert(path.startsWith(`M0 ${w / 2}A`) && path.includes(`${w / 2} ${h}C`) && path.endsWith('Z'), path);
    assert(
      (path.match(/-?[\d.]+/g) ?? []).every((x) => +x >= 0 && +x <= h),
      path,
    );
  }
});

group('Focus');
const { focusAim } = await cut<{ focusAim: (o: object) => string }>(
  'src/shell/search-trip.ts',
  /^export function focusAim[\s\S]*?^}/gm,
  '{ focusAim }',
);
test('focusAim: the heading once something is chosen, never the destination; else back where one was', () => {
  eq(focusAim({ row: false, field: null, chosen: true }), 'title', 'the first destination');
  eq(focusAim({ row: false, field: 'to', chosen: true }), 'title', 'another destination');
  eq(focusAim({ row: false, field: 'to', chosen: false }), 'to', 'the search closed with nothing chosen');
  eq(focusAim({ row: false, field: 'options', chosen: false }), 'options', 'the options closed');
  eq(focusAim({ row: false, field: null, chosen: false }), 'title');
  eq(focusAim({ row: true, field: null, chosen: false }), 'row', 'back from a journey');
});
test('a field with the focus: the ring is the whole row’s, inside its own height and the card’s corners', () => {
  const css = read('apps/web/styles/search13.css').replace(/\s+/g, ' ');
  assert(/\.look-end-go:focus-visible \{ outline: none; \}/.test(css), 'not round the words alone');
  const ring = css.match(/\.look-end:has\(\.look-end-go:focus-visible\)::after \{([^}]*)\}/)?.[1] ?? '';
  assert(
    /inset: [1-9]/.test(ring) && /border-radius: var\(--corner-/.test(ring) && /pointer-events: none/.test(ring),
    `the row's: ${ring}`,
  );
});

group('Stylesheet and words');
test('search13.css: each rule needs the switch, colours are the frame’s, and only the new look loads it', () => {
  const css = read('apps/web/styles/search13.css')
      .replace(/\/\*[\s\S]*?\*\//g, '')
      .replace(/url\("[^"]*"\)/g, 'url()'),
    rules = [...css.matchAll(/(?:^|[{}])\s*([^{}@]+)\{/g)]
      .map((m) => m[1].trim())
      .filter((s) => !/^(from|to|\d)/.test(s));
  assert(rules.length > 100, 'read');
  for (const s of rules) {
    let depth = 0,
      one = '';
    const parts: string[] = [];
    for (const c of s) {
      depth += c === '(' ? 1 : c === ')' ? -1 : 0;
      if (c === ',' && !depth) parts.push(one), (one = '');
      else one += c;
    }
    for (const part of [...parts, one]) assert(part.trim().startsWith(':root[data-look]'), part.trim());
  }
  deepEq(
    (css.match(/#[\da-f]{3,8}\b/gi) ?? []).filter((c) => !/^#(FFFFFF|000)$/i.test(c)),
    [],
    'a colour of its own',
  );
  assert(
    !/search13\.css/.test(read('apps/web/index.html')) && !/search13\.css/.test(read('apps/web/src/main.ts')),
    'not without the switch',
  );
});
test('the words of the search and the keys are there in German, French and Italian', () => {
  const words = [
    'Starting point',
    'Stop, place or address',
    'Search a start',
    'Close the search',
    'When',
    'Last connection',
    'Later journeys',
    'Show on the map',
    'Keyboard',
    'Now, Map, Explore',
    'Through the list',
    'One step back',
    'This overview',
    'Board {1}',
    '{1} journeys found, the first at {2}',
    'Platform {1}, changed from {2}',
    'Pick a destination above.',
    'No stay',
    'Less outside',
    'Set home',
    'Set work',
    'More',
    'Earlier',
  ];
  for (const l of ['de', 'fr', 'it']) {
    const raw = read(`shared/i18n/${l}.json`),
      have = JSON.parse(raw) as Record<string, string>;
    for (const w of words) assert(have[w], `${l}: ${w}`);
    for (const w of words) eq(raw.split(`\n${JSON.stringify(w)}: `).length, 2, `${l}: once: ${w}`);
  }
});
finish();
