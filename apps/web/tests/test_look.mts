// Which look the page has, and the new one's frame: it is on for everyone, and with ?look=old nothing of it is there;
// pages, sizes, the room for the map, and the colours in one place.
//   node apps/web/tests/test_look.mts
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { inlineScript, makeScripts, published } from '../scripts/build.mts';
import { LOOK_FILES, LOOK_STYLES } from '../src/sw/names.ts';
import { settingsCopy } from '../src/settings-store.ts';
import { useBackend } from '../src/store.ts';
import { DEFAULT_LOOK, readLook } from '../src/shell/look.ts';
import { contentLeft, foldsAtFirst, isBusy, pageOf, shownPage, sideOf, sizeOf, spaceOf } from '../src/shell/pages.ts';
import { stillHtml } from '../src/shell/still.ts';
import { BESIDE, COLUMN, ICONS, STEP, parts, reaches, share } from '../src/shell/menu-veil.ts';
import { LEAVE, REST, sideOver } from '../src/shell/side-over.ts';
import { ROOT, assert, deepEq, eq, finish, group, memStorage, test, testAsync, withRules } from './test-util.mts';
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8');

group('The switch');
test('readLook: the new look is on without anything, ?look=old goes back and is remembered, no link carries it', () => {
  eq(DEFAULT_LOOK, '13', 'on for everyone');
  deepEq(readLook('', null), { on: true, search: '' });
  deepEq(readLook('?walk=zurich-hb', null), { on: true, search: '?walk=zurich-hb' });
  deepEq(readLook('?look=old', null), { on: false, keep: 'old', search: '' });
  deepEq(readLook('?a=1&look=old&b=%20x', '13'), { on: false, keep: 'old', search: '?a=1&b=%20x' });
  deepEq(readLook('', 'old'), { on: false, search: '' });
  deepEq(readLook('?look=13', 'old'), { on: true, keep: '13', search: '' });
  deepEq(readLook('?look=12&a', 'old'), { on: false, search: '?look=12&a' });
  deepEq(readLook('?outlook=old', null), { on: true, search: '?outlook=old' });
  deepEq(readLook('', 'something else'), { on: true, search: '' });
});
test('with the one line changed back, everyone who never chose has the old look, and who chose keeps it', () => {
  deepEq(readLook('', null, 'old'), { on: false, search: '' });
  deepEq(readLook('', '13', 'old'), { on: true, search: '' });
  deepEq(readLook('?look=13', null, 'old'), { on: true, keep: '13', search: '' });
});
const STYLES = {
    __LOOK_SHELL__: '"look-shell-0123456789.css"',
    __LOOK_PAGES__: '"look-pages-0123456789.css"',
    __LOOK_FIRST__: '["chunks/frame-ABCDEFGH.js"]',
  },
  FILES = ['look-shell-0123456789.css', 'look-pages-0123456789.css', 'chunks/frame-ABCDEFGH.js'];
const code = inlineScript(true, 'src/inline/look.ts', STYLES);
function open(search: string, storage: ReturnType<typeof memStorage> | null, theme = 'light', more = {}) {
  const added: Record<string, unknown>[] = [],
    replaced: string[] = [],
    dataset: Record<string, string> = { theme, ...more },
    bar: string[] = [];
  vm.runInNewContext(code, {
    location: { search, pathname: '/app/', hash: '#go=home' },
    history: { state: null, replaceState: (_s: unknown, _t: string, url: string) => replaced.push(url) },
    get localStorage() {
      if (!storage) throw new Error('blocked');
      return storage;
    },
    document: {
      documentElement: { dataset },
      createElement: () => ({ setAttribute() {} }),
      head: { append: (el: Record<string, unknown>) => added.push(el) },
      querySelector: (sel: string) =>
        sel === 'meta[name="theme-color"]' ? { setAttribute: (_n: string, v: string) => bar.push(v) } : null,
    },
  });
  return { look: dataset.look, css: added.map((el) => el.href), replaced, bar };
}
test('src/inline/look.ts: with ?look=old the page is the one before: no attribute, no stylesheet, its own colour', () => {
  const storage = memStorage(),
    none = { look: undefined, css: [], replaced: [], bar: [] },
    there = { look: '13', css: FILES, replaced: [], bar: ['#FFFFFF'] };
  deepEq(open('', storage), there);
  eq(storage.getItem('look'), null, 'nothing is written for who never chose');
  deepEq(open('', null), there, 'storage blocked');
  deepEq(open('?look=old', storage), { ...none, replaced: ['/app/#go=home'] });
  eq(storage.getItem('look'), 'old');
  deepEq(open('', storage), none);
  deepEq(open('?look=13', storage), { ...there, replaced: ['/app/#go=home'] });
  eq(storage.getItem('look'), '13');
  deepEq(open('', storage), there);
  eq(open('?look=old', null).look, undefined, 'storage blocked: for this visit');
  deepEq(
    open('', memStorage(), 'light', { lookLost: '' }),
    none,
    "a copy without the look's files (apps/web/src/sw/sw.ts)",
  );
});
test("the browser's bars have the page's own colour from the first moment, light and dark", () => {
  const css = read('apps/web/styles/shell.css'),
    pages = [...css.matchAll(/--l-page: (#\w+);/g)].map((m) => m[1].toUpperCase());
  deepEq(
    [open('', null).bar[0], open('', null, 'dark').bar[0]].map((c) => c.toUpperCase()),
    pages,
  );
});
withRules();
await (await import('../src/rules.ts')).loadRules();
test('both looks share the first-use vehicle choice and preserve explicit switches', () => {
  const db = memStorage();
  useBackend(db);
  try {
    const first = settingsCopy();
    assert(first.get().liveVehicles && !first.get().autoSpeed && !first.get().fareTracking);
    eq(db.getItem('app-settings'), null);
    for (const chosen of [false, true]) {
      first.set({ liveVehicles: chosen });
      const saved = db.getItem('app-settings');
      for (const look of ['old', '13']) {
        eq(readLook('?look=' + look, null).on, look === '13');
        eq(settingsCopy().get().liveVehicles, chosen);
        eq(db.getItem('app-settings'), saved);
      }
    }
    db.setItem('app-settings', JSON.stringify({ liveVehicles: 'true' }));
    assert(!settingsCopy().get().liveVehicles);
  } finally {
    useBackend(undefined);
  }
});
test('its styles are written into the page where they belong, before anything is drawn, and only with the switch', () => {
  const css = inlineScript(true, 'src/inline/look-css.ts', STYLES);
  const written = (look: string | undefined, id: string) => {
    const out: string[] = [];
    vm.runInNewContext(css, {
      document: {
        documentElement: { dataset: { look } },
        currentScript: { id },
        write: (html: string) => out.push(html),
        createElement: () => ({
          setAttribute() {},
          get outerHTML() {
            return `<link rel="${(this as unknown as { rel: string }).rel}" href="${(this as unknown as { href: string }).href}">`;
          },
        }),
      },
    });
    return out;
  };
  deepEq(
    [written('13', 'lookShell'), written('13', 'lookPages')],
    FILES.slice(0, 2).map((f) => [`<link rel="stylesheet" href="${f}">`]),
  );
  deepEq([written(undefined, 'lookShell'), written(undefined, 'lookPages')], [[], []]);
  const html = read('apps/web/index.html'),
    at = (s: string) => {
      const i = html.indexOf(s);
      assert(i > 0, s);
      return i;
    };
  assert(
    at('src/inline/look.ts') < at('rel="stylesheet"') && at('src/inline/look.ts') < at('rel="modulepreload"'),
    'the look before the first stylesheet, which its script would wait for',
  );
  assert(
    at('look-css.ts id="lookShell"') < at('<style>') &&
      at('href="travel.css"') < at('look-css.ts id="lookPages"') &&
      at('look-css.ts id="lookPages"') < at('<body>'),
    "the frame before the page's own rules, the pages after them",
  );
  const late = fs
    .readdirSync(path.join(ROOT, 'apps/web/src/shell'))
    .map((f) => `apps/web/src/shell/${f}`)
    .concat('apps/web/src/explore/index.ts')
    .filter((f) => /rel: 'stylesheet'/.test(read(f)));
  deepEq(late, [], 'no part brings its styles after its content');
});
await testAsync(
  'the release names them by content, and lists for the service worker what a start without a connection needs',
  async () => {
    const made = await makeScripts(true, false, process.env.SANTIAGO_TEST_WASM),
      page = String(made.find((m) => m.file === 'index.html')!.content),
      names = made.map((m) => m.file),
      listed = JSON.parse(LOOK_FILES.exec(page)![1]) as string[];
    const styles = names.filter((f) => LOOK_STYLES.test(f));
    eq(styles.length, 2);
    for (const f of styles) assert(listed.includes(f), f);
    for (const f of listed) assert(names.includes(f), `${f} is published`);
    const look = page
        .split('<script>')
        .map((x) => x.split('</script>')[0])
        .find((x) => x.includes('modulepreload') && x.includes('theme-color'))!,
      first = [...look.matchAll(/chunks\/[\w.-]+\.js/g)].map(([f]) => f);
    for (const part of ['frame', 'map13', 'engine-rpc'])
      assert(
        first.some((f) => f.startsWith(`chunks/${part}-`)),
        `${part} is asked for as the page is read`,
      );
    for (const f of first)
      assert(
        names.includes(f) && !page.includes(`rel="modulepreload" href="${f}"`),
        `${f}: published, and only with the new look`,
      );
    for (const part of ['frame', 'map13', 'model-layer'])
      assert(
        listed.some((f) => f.startsWith(`chunks/${part}-`)),
        part,
      );
    const text = (n: string) =>
      String(new TextDecoder().decode(made.find((m) => m.file.startsWith(n))!.content as Uint8Array));
    for (const rule of ['.look-shell', '.look-strip']) assert(text('look-shell-').includes(rule), rule);
    for (const rule of ['.now-card', '.ex-page', '.look-end', '.map-sheet'])
      assert(text('look-pages-').includes(rule), rule);
    for (const f of ['shell.css', 'now.css', 'trip.css'])
      assert(!published(f, new Set(names)), `${f}: only by its content's name`);
  },
);
await testAsync('without its styles the page is the old one for the visit, not half of the new', async () => {
  const page = (sheets: unknown[]) => {
    const dataset: Record<string, string> = { look: '13' };
    return {
      dataset,
      document: { documentElement: { dataset }, querySelectorAll: () => sheets.map((sheet) => ({ sheet })) },
    };
  };
  let n = 0;
  const asks = async (p: ReturnType<typeof page>) => {
    (globalThis as { document?: unknown }).document = p.document;
    try {
      const m = (await import(`../src/shell/look.ts?${n++}`)) as { lookIs13(): boolean; lookLost(): boolean };
      return [m.lookIs13(), m.lookLost()];
    } finally {
      delete (globalThis as { document?: unknown }).document;
    }
  };
  const sheet = { cssRules: [{}] },
    whole = page([sheet, sheet]),
    chrome = page([sheet, null]),
    safari = page([sheet, { cssRules: [] }]);
  deepEq([await asks(whole), whole.dataset.look], [[true, false], '13']);
  for (const half of [chrome, safari]) deepEq([await asks(half), half.dataset.look], [[false, true], undefined]);
});
test('the page itself names nothing of the new look but the switch, and main.ts starts the frame only with it', () => {
  const html = read('apps/web/index.html');
  assert(!/data-look|shell\.css|look-shell/.test(html), 'index.html');
  assert(
    /look13 \? undefined : home\.start\(\)/.test(read('apps/web/src/main.ts')) &&
      /look13 \? startFrame\(\) : null/.test(read('apps/web/src/main.ts')),
    'main.ts',
  );
});
test('shell.css: each rule needs the switch, and the colours are in the first blocks only', () => {
  const css = read('apps/web/styles/shell.css').replace(/\/\*[\s\S]*?\*\//g, ''),
    selectors = [...css.matchAll(/(?:^|[{}])\s*([^{}@]+)\{/g)].map((m) => m[1].trim());
  assert(selectors.length > 100, 'read');
  for (const s of selectors) {
    // (commas inside :is() do not part selectors)
    let depth = 0,
      one = '';
    const parts: string[] = [];
    for (const c of s)
      (depth += c === '(' ? 1 : c === ')' ? -1 : 0), c === ',' && !depth ? (parts.push(one), (one = '')) : (one += c);
    for (const p of [...parts, one]) assert(p.trim().startsWith(':root[data-look]'), p.trim());
  }
  const rest = css.slice(css.indexOf('--navy:'));
  deepEq(
    [...new Set(rest.match(/#[0-9a-fA-F]{3,8}\b/g))]
      .map((c) => c.toUpperCase())
      .filter((c) => !['#FFFFFF', '#000'].includes(c)),
    [],
    'white on photos and masks apart, no colour below the blocks',
  );
});

group('The first picture, before the app runs');
const RELEASE = String(
    (await makeScripts(true, false, process.env.SANTIAGO_TEST_WASM)).find((m) => m.file === 'index.html')!.content,
  ),
  STILL = RELEASE.split('<script>')
    .map((x) => x.split('</script>')[0])
    .find((x) => x.includes('look-still'))!;
/** What the script writes into the page: the page's name and size, and the words. */
function still({
  look = '13',
  language = null as string | null,
  width = 390,
  hash = '',
  search = '',
  state = null as unknown,
  sheet = { cssRules: [{}] } as unknown,
  onboarding = undefined as string | undefined,
}) {
  const words = [{ textContent: '' }, { textContent: '' }],
    dataset: Record<string, string | undefined> = { look, onboarding },
    made: string[] = [];
  const document = {
    documentElement: { dataset },
    querySelectorAll: () => [{ sheet }],
    currentScript: {
      insertAdjacentHTML: (_: string, html: string) => made.push(html),
      previousElementSibling: { querySelector: (q: string) => words[q === 'h1' ? 0 : 1] },
    },
  };
  vm.runInNewContext(STILL, {
    document,
    location: { hash, search },
    history: { state },
    URLSearchParams,
    localStorage: { getItem: (k: string) => (k === 'app-language' ? language : null) },
    matchMedia: (q: string) => ({ matches: width <= parseFloat(q.split(':')[1]) }),
  });
  return made.length ? [dataset.page, dataset.size, ...words.map((w) => w.textContent)] : null;
}
test('the frame of Now stands in the page as it is read, in the languages the app has itself', () => {
  deepEq(still({}), ['now', 'phone', 'Now', 'Where to?']);
  deepEq(still({ width: 820, language: 'de' }), ['now', 'between', 'Jetzt', 'Wohin?']);
  deepEq(still({ language: 'fr' }), ['now', 'phone', 'Maintenant', 'Où aller\u00a0?']);
  deepEq(still({ language: 'it' }), ['now', 'phone', 'Adesso', 'Verso dove?']);
});
test('it does not where something else comes: the old look, the desktop, a link, the introduction, another language, no styles', () => {
  for (const other of [
    { look: '' },
    { width: 1000 },
    { hash: '#x' },
    { search: '?walk=zurich-hb' },
    { state: { layers: { layers: [{ k: 'page' }] } } },
    { onboarding: 'first' },
    { language: 'es' },
    { sheet: null },
    { sheet: { cssRules: [] } },
  ])
    eq(still(other), null, JSON.stringify(other));
});
test('nothing in it can be tapped or read out, and the frame takes it away', () => {
  assert(
    stillHtml().startsWith('<div class="look-shell look-still" aria-hidden="true" inert>') &&
      !/<button|<a |id=/.test(stillHtml()),
    'inert',
  );
  assert(read('apps/web/src/shell/frame.ts').includes("querySelector('.look-still')?.remove()"), 'frame.ts');
});

group('The frame');
test('sizes, pages and the room they leave of the map', () => {
  deepEq([390, 699, 700, 999, 1000, 1440].map(sizeOf), ['phone', 'phone', 'between', 'between', 'desktop', 'desktop']);
  deepEq(['map', 'explore', 'now', 'trips', undefined].map(pageOf), ['map', 'explore', 'now', 'now', 'now']);
  // A column (Now, a journey, the search, a card in it) makes the sidebar narrow, whatever was chosen; without one it is whole or folded
  deepEq(
    [
      sideOf('desktop', 'now', false, false),
      sideOf('desktop', 'now', false, true),
      sideOf('desktop', 'map', true, false),
      sideOf('desktop', 'explore', true, true),
    ],
    ['narrow', 'narrow', 'narrow', 'narrow'],
  );
  deepEq(
    [
      sideOf('desktop', 'map', false, false),
      sideOf('desktop', 'explore', false, false),
      sideOf('desktop', 'map', false, true),
    ],
    ['open', 'open', 'folded'],
  );
  deepEq([sideOf('between', 'now', false, false), sideOf('phone', 'map', true, false)], [null, null]);
  deepEq(spaceOf('narrow', 'now'), { sheet: 508, side: 544, foot: 0 });
  deepEq(spaceOf('open', 'map'), { sheet: 508, side: 300, foot: 0 });
  deepEq(spaceOf('folded', 'map'), { sheet: 508, side: 48, foot: 0 });
  deepEq(spaceOf('narrow', 'map'), { sheet: 508, side: 124, foot: 0 });
  deepEq([1000, 1083, 1084, 1440].map(foldsAtFirst), [true, true, false, false]);
  const css = read('apps/web/styles/shell.css').replace(/\s+/g, ' ');
  for (const side of ['open', 'folded', 'narrow'] as const)
    assert(css.includes(`[data-look][data-sidebar="${side}"] { --content-left: ${contentLeft(side)}px; }`), side);
  deepEq(spaceOf(null, 'map'), { sheet: 444, side: 48, foot: 160 });
});
test("the menu's blur: strong at the left whole, as far as the words reach, and gone where the page beside it begins", () => {
  const words = [
      { right: 165, top: 90, bottom: 110 },
      { right: 120, top: 300, bottom: 320 },
    ],
    rows = reaches(150, words, BESIDE);
  for (const w of words)
    assert(share(w.right - 25, rows[Math.floor((w.top + w.bottom) / 2 / STEP)], BESIDE) > 0.9, 'under the words');
  assert(
    rows.every((r) => share(0, r, BESIDE) === 1 && share(280, r, BESIDE) === 0),
    'at the edge all of it, beside it nothing',
  );
  assert(
    rows.every((r, i) => !i || Math.abs(r - rows[i - 1]) < 6),
    'a calm contour',
  );
  deepEq(
    [parts(1), parts(0)],
    [
      [1, 1],
      [0, 0],
    ],
  );
});
test('narrow, the blur ends before the column; open over it, it covers its words too', () => {
  const words = [{ right: 165, top: 90, bottom: 110 }],
    thin = reaches(150, [], ICONS),
    wide = reaches(150, words, COLUMN);
  assert(
    thin.every((r) => share(34, r, ICONS) > 0.99 && share(contentLeft('narrow'), r, ICONS) < 0.01),
    'under the icons only',
  );
  assert(
    wide.every((r) => share(200, r, COLUMN) > 0.99 && share(400, r, COLUMN) < 0.01),
    'under the words as strong between them as behind them',
  );
});
test('the narrow sidebar opens under the mouse after a rest and at once with the keyboard, and goes back', () => {
  let timer: { fn: () => void; ms: number } | null = null;
  const seen: boolean[] = [],
    over = sideOver(
      (open) => seen.push(open),
      (fn, ms) => ((timer = { fn, ms }), 1),
      () => {
        timer = null;
      },
    );
  const wait = () => {
    const t = timer;
    timer = null;
    t?.fn();
    return t?.ms ?? 0;
  };
  over.hover(true);
  eq(timer, null, 'whole: nothing to open');
  over.hover(false);
  over.allow(true);
  over.hover(true);
  over.hover(false);
  eq(timer, null, 'passed over');
  over.hover(true);
  deepEq([wait(), over.isOpen()], [REST, true]);
  over.hover(false);
  deepEq([over.isOpen(), wait(), over.isOpen()], [true, LEAVE, false]);
  over.focus(true);
  eq(over.isOpen(), true, 'the keyboard');
  over.focus(false);
  eq(wait(), LEAVE);
  // Held by the two lines: the mouse may leave; a click beside it, a choice or Escape closes it
  for (const close of [over.release, over.done, over.hold]) {
    over.hold();
    over.hover(true);
    over.hover(false);
    deepEq([wait(), over.isOpen(), over.isHeld()], [0, true, true]);
    close();
    deepEq([over.isOpen(), over.isHeld()], [false, false]);
  }
  // After a choice it stays narrow under the mouse until that has left
  over.hover(true);
  wait();
  over.done();
  over.hover(true);
  deepEq([over.isOpen(), wait()], [false, 0]);
  over.hover(false);
  over.hover(true);
  deepEq([wait(), over.isOpen()], [REST, true]);
  over.allow(false);
  eq(over.isOpen(), false, 'the column closed: whole again');
  assert(
    seen.every((v, i) => v === !(i % 2)),
    'said only when it changes',
  );
});
test('a page steps aside for a journey or the search, and on a phone for a card on the map', () => {
  const body = (...classes: string[]) =>
    ({
      matches: (s: string) =>
        classes.some((c) =>
          s
            .split(',')
            .some((one) => one.split(':')[0] === '.' + c && !classes.some((not) => one.includes(`:not(.${not})`))),
        ),
    }) as unknown as Element;
  eq(isBusy(body(), null, 'phone'), false);
  eq(isBusy(body('journey-mode'), 'plan', 'desktop'), true);
  eq(isBusy(body('journey-mode', 'plan-open', 'trip-away'), 'trip-away', 'desktop'), false, 'followed out of sight');
  eq(isBusy(body('searching'), 'search', 'phone'), true);
  eq(isBusy(body(), 'pins', 'phone'), true);
  eq(isBusy(body(), 'pins', 'desktop'), false);
  deepEq(
    [
      shownPage('now', 'popup', 'phone'),
      shownPage('now', 'popup', 'desktop'),
      shownPage('now', 'page', 'phone'),
      shownPage('explore', null, 'phone'),
    ],
    ['map', 'now', 'now', 'explore'],
  );
  eq(isBusy(body(), 'page', 'phone'), false);
});

finish('look');
