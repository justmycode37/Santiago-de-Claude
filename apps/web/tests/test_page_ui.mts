// DOM/page UI tests: history layers stack, map-bar pointer gestures, satellite reveal
// transitions, and tilejson first-tile/style preloading.
//   node apps/web/tests/test_page_ui.mts
import nodeAssert from 'node:assert/strict';
import { LAYERS_OF_13, LAYERS_OF_OLD } from '../src/shell/look.ts';
import {
  LAYERS,
  addressOf,
  arrive,
  isMark,
  markIn,
  planHistory,
  type HistoryMark,
  type LayerEntry,
} from '../src/layers.ts';
import { revealPhotos } from '../src/map-style.ts';
import { firstTiles } from '../src/first-tiles.ts';
import { fakeMap } from './fake-map.mts';
import { pictureShift, readPicture, type MapPicture } from '../src/map-picture-format.ts';
import {
  assert,
  deepEq,
  eq,
  fakeClassList,
  finish,
  group,
  test,
  testAsync,
  tick,
  withRules,
  withGlobals,
} from './test-util.mts';

withRules();
await (await import('../src/rules.ts')).loadRules();

group('History layers & stack');
test('what a tab kept from the other look opens without the layers only that one has', () => {
  const [home, plan, follow] = ['home', 'plan', 'follow'].map((k): LayerEntry => ({ k, id: k })),
    kinds = (m: HistoryMark | null) => m && [m.pos, m.floor, ...m.layers.map((l) => l.k)].join(' ');
  const kept = { pos: 3, floor: 2, layers: [home, plan, follow] },
    whole = { pos: 1, floor: 0, layers: [plan] };
  assert(
    kinds(markIn(kept, new Set(LAYERS_OF_OLD))) === '3 1 plan follow' &&
      markIn(whole, new Set(LAYERS_OF_OLD)) === whole &&
      markIn({ pos: 0 }, new Set()) === null,
  );
  assert(
    kinds(
      markIn(
        { pos: 1, floor: 1, layers: [{ k: 'page', id: 'p' }, plan, follow, { k: 'trip-away', id: 'a' }] },
        new Set(LAYERS_OF_13),
      ),
    ) === '1 0 plan follow',
  );
  for (const hidden of [LAYERS_OF_OLD, LAYERS_OF_13]) {
    const layers = hidden.map((k) => ({ k, id: k }));
    const saved = { pos: layers.length, floor: layers.length, layers: [...layers, plan, follow] };
    deepEq(markIn(saved, new Set(hidden)), { pos: layers.length, floor: 0, layers: [plan, follow] });
  }
});
test('planHistory, arrive, Back/Forward/reload/links, fuzzing, LAYERS stack & addressOf', () => {
  const REOPEN = new Set(['home', 'plan', 'trip', 'settings', 'event', 'follow']);
  class Page {
    entries: HistoryMark[] = [{ pos: 0, floor: 0, layers: [] }];
    i = 0;
    stack: LayerEntry[] = [];
    backs = 0;
    pushesAfterBack = 0;
    private wentBack = false;
    private n = 0;
    get at() {
      return this.entries[this.i];
    }
    sync() {
      for (const op of planHistory(this.at, this.stack)) {
        if (op.op === 'back') [this.i, this.backs, this.wentBack] = [this.i - op.n, this.backs + 1, true];
        else if (op.op === 'replace') this.entries[this.i] = op.mark;
        else {
          if (this.wentBack) this.pushesAfterBack++;
          this.entries.splice(++this.i, Infinity, op.mark);
        }
      }
      this.wentBack = false;
    }
    open(k: string, d?: unknown) {
      const j = this.stack.findIndex((e) => e.k === k);
      if (j >= 0) this.stack[j] = { ...this.stack[j], d };
      else this.stack.push({ k, id: `${k}${++this.n}`, ...(d !== undefined ? { d } : {}) });
    }
    close(k: string) {
      const j = this.stack.findIndex((e) => e.k === k);
      if (j >= 0) this.stack.splice(j);
    }
    back = (n = 1) => (this.i - n < 0 ? false : (this.go(-n), true));
    forward = (n = 1) => (this.i + n >= this.entries.length ? false : (this.go(n), true));
    private go(d: number) {
      const was = this.at;
      this.i += d;
      const a = arrive(this.stack, was, this.at);
      if (a.kind === 'stale') return void (this.i -= a.n);
      if (a.kind === 'close') this.stack.splice(this.stack.length - a.close);
      if (a.kind === 'reopen')
        for (const e of a.open)
          if (REOPEN.has(e.k)) this.stack.push(e);
          else break;
      this.sync();
    }
    reload() {
      const cut = this.at.layers.findIndex((e) => !REOPEN.has(e.k));
      this.stack = cut < 0 ? this.at.layers.slice() : this.at.layers.slice(0, cut);
      this.sync();
    }
    kinds = () => this.stack.map((e) => e.k).join(' ');
    consistent() {
      if (sharedDepth(this.at.layers, this.stack) !== this.stack.length || this.at.layers.length !== this.stack.length)
        return false;
      for (let j = 1; j <= this.i; j++) {
        const a = this.entries[j - 1],
          b = this.entries[j];
        if (
          b.layers.length > b.floor &&
          (b.layers.length !== a.layers.length + 1 || sharedDepth(a.layers, b.layers) !== a.layers.length)
        )
          return false;
      }
      return true;
    }
    history = () =>
      this.entries
        .slice(0, this.i + 1)
        .map((m) => m.layers.map((e) => e.k).join('+') || 'map')
        .join(' | ');
  }
  const act = (p: Page, f: () => void) => (f(), p.sync());
  const openAll = (p: Page, ...ks: (string | [string, unknown])[]) =>
    ks.forEach((k) => act(p, () => (Array.isArray(k) ? p.open(k[0], k[1]) : p.open(k))));
  const run = (steps: (p: Page) => void) => {
    const p = new Page();
    steps(p);
    return p;
  };
  const drain = (p: Page) => {
    const out: string[] = [];
    while (p.back()) out.push(p.kinds() || 'map');
    return out;
  };
  const p = run((q) => openAll(q, 'search'));
  eq(p.history(), 'map | search');
  act(p, () => (p.close('search'), p.open('plan')));
  assert(p.history() === 'map | plan' && p.backs === 0, 'swap search->plan');
  openAll(p, 'trip', ['step', 2], ['step', 3]);
  assert(p.history() === 'map | plan | plan+trip | plan+trip+step' && p.at.layers[2].d === 3, 'step rewrite');
  assert(drain(p).join(' / ') === 'plan trip / plan / map' && p.i === 0 && !p.back(), 'back to root');
  const ph = run((q) => openAll(q, ['home', 'mid'], ['home', 'full'], 'menu', 'views'));
  ph.back();
  eq(ph.kinds(), 'home menu');
  ph.back();
  assert(ph.kinds() === 'home' && ph.stack[0].d === 'full', 'home keeps height');
  ph.back();
  assert(ph.i === 0 && !ph.back(), 'one Back lowers home');
  ph.forward();
  assert(ph.kinds() === 'home' && ph.stack[0].d === 'full', 'Forward restores sheet');
  openAll(ph, 'plan', ['plan', 'Bern'], 'journey-sheet');
  act(ph, () => (ph.close('journey-sheet'), ph.open('trip')));
  openAll(ph, 'follow', 'journey-sheet');
  eq(drain(ph).join('/'), 'home plan trip follow/home plan trip/home plan/home/map');
  const opened = (q: Page) => openAll(q, 'plan', 'trip', 'time');
  const a = run((q) => (opened(q), q.back())),
    b = run((q) => (opened(q), act(q, () => q.close('time'))));
  const c = run((q) => (opened(q), q.back(3))),
    d = run((q) => (opened(q), act(q, () => q.close('plan'))));
  const e = run((q) => (opened(q), q.back(), act(q, () => q.close('trip'))));
  const p2 = run((q) => (openAll(q, 'plan', 'trip', ['step', 1]), act(q, () => q.close('trip'))));
  const p3 = run((q) => (openAll(q, 'plan', 'trip', 'settings'), q.back(), q.back()));
  const s = run((q) => (openAll(q, 'plan', 'search'), q.back(), q.forward()));
  const t = run((q) => (openAll(q, ['plan', 'A'], 'settings'), q.back(), q.back(), openAll(q, 'event')));
  const sw = run((q) => (openAll(q, 'search'), act(q, () => (q.close('search'), q.open('popup')))));
  const pr = run((q) => (openAll(q, 'plan', 'trip', 'follow', 'popup'), q.reload()));
  const lnk = run(
    (q) => (
      (q.stack = [
        { k: 'plan', id: 'p' },
        { k: 'trip', id: 't' },
      ]),
      q.sync()
    ),
  );
  const fl = run((q) => {
    q.entries = [{ pos: 0, floor: 1, layers: [{ k: 'settings', id: 's' }] }];
    q.stack = q.entries[0].layers.slice();
    openAll(q, 'language');
    act(q, () => q.close('language'));
  });
  eq(
    [a.history(), a.kinds(), p3.kinds(), t.history(), sw.history(), fl.history()],
    [b.history(), b.kinds(), 'plan', 'map | event', 'map | popup', 'settings'],
  );
  p3.forward();
  eq(p3.kinds(), 'plan trip');
  p3.forward();
  eq(p3.kinds(), 'plan trip settings');
  act(fl, () => fl.close('settings'));
  assert(
    c.history() === d.history() &&
      d.kinds() === '' &&
      d.pushesAfterBack === 0 &&
      d.consistent() &&
      e.kinds() === 'plan' &&
      e.history() === 'map | plan' &&
      e.consistent() &&
      e.back() &&
      e.kinds() === '' &&
      !e.back() &&
      p2.kinds() === 'plan' &&
      p2.history() === 'map | plan' &&
      p2.forward() &&
      p2.kinds() === 'plan trip' &&
      (!p2.forward() || p2.kinds() === 'plan trip') &&
      p2.consistent() &&
      s.kinds() === 'plan' &&
      s.i === 1 &&
      s.consistent() &&
      pr.kinds() === 'plan trip follow' &&
      pr.history() === 'map | plan | plan+trip | plan+trip+follow' &&
      pr.back() &&
      pr.kinds() === 'plan trip' &&
      lnk.history() === 'map | plan | plan+trip' &&
      lnk.back() &&
      lnk.kinds() === 'plan' &&
      lnk.back() &&
      lnk.kinds() === '' &&
      !lnk.back() &&
      fl.history() === 'map' &&
      fl.i === 0,
  );
  let seed = 7,
    bad = 0;
  const rnd = (n: number) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
  const KINDS = ['search', 'plan', 'trip', 'step', 'popup', 'time', 'settings', 'event', 'follow'];
  for (let r = 0; r < 200; r++) {
    const q = new Page();
    for (let st = 0; st < 25; st++) {
      const roll = rnd(10);
      if (roll < 4) act(q, () => q.open(KINDS[rnd(KINDS.length)], rnd(3)));
      else if (roll < 6 && q.stack.length) act(q, () => q.close(q.stack[rnd(q.stack.length)].k));
      else if (roll < 7 && q.stack.length > 1)
        act(q, () => (q.close(q.stack.at(-1)!.k), q.open(KINDS[rnd(KINDS.length)])));
      else if (roll < 9) q.back();
      else if (rnd(2)) q.forward();
      else q.reload();
      if (!q.consistent()) {
        bad++;
        break;
      }
    }
  }
  eq(bad, 0);
  const shut: string[] = [];
  const [ski, mtb, settings] = ['t-ski', 't-mtb', 't-settings'].map((k) =>
    LAYERS.kind(k, { close: () => void shut.push(k) }),
  );
  for (const fn of [() => ski.open(), () => mtb.open(), () => ski.out(), () => ski.open()]) fn();
  assert(LAYERS.top() === 't-ski' && mtb.isOpen() && !shut.length, 'out then open');
  for (const fn of [
    () => mtb.out(),
    () => ski.close(),
    () => mtb.open(),
    () => settings.open(),
    () => LAYERS.drop('t-mtb'),
  ])
    fn();
  assert(!mtb.isOpen() && LAYERS.top() === 't-settings' && shut.join() === 't-ski,t-mtb', 'drop keeps above');
  settings.close();
  const pd = run((q) => (openAll(q, 'mtb', 'settings'), act(q, () => q.stack.splice(0, 1))));
  const ours = ['from', 'to', 't', 'arr', 'o', 'j', 'go'];
  const plan: LayerEntry = { k: 'plan', id: 'a', q: { to: 'Bern~46.94897,7.43913~st:8507000', t: '2026-11-29T14:30' } };
  assert(
    pd.history() === 'map | settings' &&
      pd.consistent() &&
      !pd.pushesAfterBack &&
      isMark({ pos: 3, floor: 0, layers: [{ k: 'plan', id: 'a' }] }) &&
      !isMark({ pos: 0, floor: 2, layers: [] }) &&
      !isMark(null) &&
      !isMark({ onboardingDemo: true }),
  );
  eq(
    [
      addressOf(
        '/Santiago-de-Claude/',
        '?dev&kante=http%3A%2F%2Flocalhost%3A8080&to=old',
        [plan, { k: 'settings', id: 'b', h: 'settings' }],
        ours,
      ),
      addressOf('/x/', '?to=a&j=b', [], ours),
    ],
    [
      '/Santiago-de-Claude/?dev&kante=http%3A%2F%2Flocalhost%3A8080&to=Bern~46.94897,7.43913~st:8507000&t=2026-11-29T14:30#settings',
      '/x/',
    ],
  );
});

group('Map bar & satellite reveal');
await testAsync('map-bar swipes, holds, cancellation, touch taps & keyboard', async () => {
  class Button extends EventTarget {
    classList = fakeClassList();
    classes = this.classList.set;
    style = { setProperty() {}, removeProperty() {} };
    attrs = new Map<string, string>();
    getAttribute = (k: string) => this.attrs.get(k);
    setAttribute = (k: string, v: string) => void this.attrs.set(k, v);
    querySelector = () => new Button();
    getBoundingClientRect = () => ({ left: 20, width: 300 });
    setPointerCapture = () => {};
    click = () => this.send('click', 0, 0, 0);
    send = (type: string, x = 0, y = 0, detail = 1, pointerType = 'mouse') =>
      this.dispatchEvent(
        Object.assign(new Event(type), {
          pointerId: 1,
          pointerType,
          isPrimary: true,
          button: 0,
          clientX: x,
          clientY: y,
          detail,
        }),
      );
  }
  const [body, menu, barSatellite, menuBtn, settingsBtn, settingsPage, mapTopics, topic, manage] = Array.from(
    { length: 9 },
    () => new Button(),
  );
  const buttons = { menu, barSatellite, menuBtn, settingsBtn, settingsPage, mapTopics };
  const doc = {
    body,
    getElementById: (id: keyof typeof buttons) => buttons[id],
    elementFromPoint: (x: number, y: number) => ({
      closest: () => (y > -50 ? null : x > 240 && y < -130 ? manage : topic),
    }),
  };

  await withGlobals({ document: doc }, async () => {
    const { startMapBar, showBarView } = await import('../src/app/map-bar.ts');
    const choices: string[] = [];
    let preview: string | null = null,
      clicks = 0,
      dismissals = 0,
      changes = 0,
      opened = 0;
    topic.addEventListener('click', () => changes++);
    manage.addEventListener('click', () => opened++);
    startMapBar({
      dismissTopics: () => dismissals++,
      preview: (view) => {
        preview = view;
      },
      select: (target) => {
        choices.push(target);
        settingsPage.classList.toggle('open', target === 'settings');
        if (target !== 'settings' && target !== 'topics') showBarView(target === 'satellite');
      },
    });
    for (const b of [menuBtn, settingsBtn]) b.addEventListener('click', () => clicks++);
    body.classList.add('map-bar');
    showBarView(false);

    const drag = (tab: Button, dx: number, dy = 0, cancel = false) => {
      const before = choices.length,
        x = tab === barSatellite ? 70 : tab === menuBtn ? 170 : 270;
      tab.send('pointerdown', x);
      tab.send('pointermove', x + dx, dy);
      eq(choices.length, before);
      tab.send(cancel ? 'pointercancel' : 'pointerup', x + dx, dy);
      if (!cancel) tab.send('click');
      assert(
        !menu.classes.has('dragging') &&
          !menu.classes.has('pulling') &&
          !settingsPage.classes.has('bar-preview') &&
          preview === null,
      );
    };
    menuBtn.send('pointerdown', 170);
    menuBtn.send('pointermove', 70);
    eq(preview, 'satellite');
    menuBtn.send('pointermove', 160);
    assert(preview === 'map' && menuBtn.classes.has('selected'), 'drag back preview');
    menuBtn.send('pointerup', 170);
    menuBtn.send('click');
    deepEq(choices, ['map']);

    drag(menuBtn, -64);
    eq(barSatellite.getAttribute('aria-pressed'), 'true');
    drag(barSatellite, 64);
    eq(barSatellite.getAttribute('aria-pressed'), 'false');
    drag(menuBtn, 64);
    assert(settingsBtn.classes.has('selected'), 'settings selected');
    for (const [tab, dx, dy, cancel] of [
      [settingsBtn, -190],
      [barSatellite, 210],
      [settingsBtn, -95],
      [menuBtn, 2, -55],
      [menuBtn, 3, -16],
      [menuBtn, 35, 60],
      [menuBtn, -64, 0, true],
      [menuBtn, 95, 0, true],
    ] as [Button, number, number?, boolean?][])
      drag(tab, dx, dy, cancel);
    deepEq(choices, ['map', 'satellite', 'map', 'settings', 'satellite', 'settings', 'map', 'topics']);
    assert(clicks === 0 && menuBtn.classes.has('selected'), 'swipes & cancels');

    barSatellite.send('click', 0, 0, 0);
    eq(choices.at(-1), 'satellite');
    drag(menuBtn, 2);
    drag(settingsBtn, 0);
    eq(clicks, 2);
    settingsBtn.send('pointerdown', 270, 0, 1, 'touch');
    settingsBtn.send('pointerup', 270, 0, 1, 'touch');
    eq(clicks, 3);
    settingsBtn.send('click');
    eq(clicks, 3);

    const hold = async () => {
      menuBtn.send('pointerdown', 170);
      await tick(330);
      assert(menu.classes.has('pulling'), 'pulling');
    };
    await hold();
    menuBtn.send('pointermove', 170, -80);
    assert(topic.classes.has('aimed'), 'aimed');
    menuBtn.send('pointerup', 170, -80);
    menuBtn.send('click');
    assert(changes === 1 && clicks === 3 && !topic.classes.has('aimed'), 'hold selects topic');

    await hold();
    menuBtn.send('pointermove', 170, -80);
    menuBtn.send('pointerup', 250, -150);
    eq(opened, 1);

    for (const end of [() => menuBtn.send('pointerup', 170, 0), () => menuBtn.send('pointercancel')]) {
      await hold();
      menuBtn.send('pointermove', 170, -80);
      end();
    }
    assert(changes === 1 && dismissals === 4 && !menu.classes.has('pulling'), 'cancelled holds');

    await hold();
    for (const [x, y] of [
      [187, -9],
      [229, -35],
    ])
      menuBtn.send('pointermove', x, y);
    menuBtn.send('pointerup', 285, -73);
    assert(changes === 2 && !settingsPage.classes.has('open'), 'diagonal drag hits topic');
  });
});

await testAsync('photos fade in over the drawn map once all in sight are there', async () => {
  const cover = { on: false, ms: 0 };
  let fade: { onfinish?: (() => void) | null; oncancel?: (() => void) | null; finish(): void } | null = null,
    reduced = false,
    draws = 0;
  const createElement = () => ({
    setAttribute: () => {},
    getContext: () => ({}),
    remove: () => (cover.on = false),
    animate: ({ opacity }: { opacity: number[] }, { duration }: { duration: number }) => {
      deepEq(opacity, [1, 0]);
      cover.ms = duration;
      return (fade = { finish: () => fade!.onfinish?.() });
    },
  });
  const map = fakeMap({ ground: { width: 1, height: 1 }, top: { after: () => (cover.on = true) }, failed: false }),
    start = () => {
      const stop = new AbortController();
      return { stop, ready: revealPhotos(map as never, () => void draws++, stop.signal) };
    };
  await withGlobals({ document: { createElement }, matchMedia: () => ({ matches: reduced }) }, async () => {
    const first = start();
    assert(cover.on && draws === 1, 'what was drawn stays over it');
    map.tell('whole');
    assert(cover.on && cover.ms >= 1000, 'a slow dissolve');
    map.tell('starts', {});
    assert(cover.on, 'a movement of the app leaves it');
    map.tell('starts', { hand: {} });
    await first.ready;
    assert(!cover.on, 'a hand does not');

    reduced = true;
    const away = start();
    map.tell('whole');
    assert(cover.on && cover.ms <= 200);
    away.stop.abort();
    await away.ready;
    assert(!cover.on, 'they are not wanted any more');

    const broken = start();
    map.failed = true;
    map.tell('whole');
    await nodeAssert.rejects(broken.ready, /cannot be drawn/);
    assert(!cover.on);
  });
});

group('The map before its program is there');
test('its first tiles are those under a flat map, no deeper than there are any', () => {
  const at = (zoom: number) =>
    firstTiles([7.4474, 46.948], zoom, 390, 844).map((u) => u.split('/').slice(-3).join('/'));
  deepEq(at(13), ['13/4265/2882.pbf', '13/4265/2883.pbf']);
  deepEq(at(13.9), at(13).slice(0, at(13.9).length), 'the engine takes the coarser ones until a zoom is full');
  assert(at(15).every((u) => u.startsWith('14/')) && at(15).length <= 4);
  deepEq(firstTiles([-180, 85], 0, 5000, 5000).length, 1);
});

test('the kept picture of the map: what is not one is not read; where it goes when the map opens somewhere else', () => {
  const pic: MapPicture = {
    centre: [7.4391, 46.94554],
    at: [195, 186],
    zoom: 15,
    w: 390,
    h: 844,
    theme: 'light',
    view: 'map',
    image: 'data:image/webp;base64,AAAA',
  };
  deepEq(readPicture(JSON.stringify(pic)), pic);
  for (const bad of [
    null,
    '',
    '{',
    'null',
    '[]',
    JSON.stringify({ ...pic, centre: [7] }),
    JSON.stringify({ ...pic, at: undefined }),
    JSON.stringify({ ...pic, zoom: '15' }),
    JSON.stringify({ ...pic, image: 'https://example.ch/a.webp' }),
    JSON.stringify({ ...pic, image: 'data:image/svg+xml;base64,AAAA' }),
  ])
    eq(readPicture(bad), null, String(bad));
  const same = pictureShift(pic, [7.4391, 46.949])!,
    east = pictureShift(pic, [7.4401, 46.949])!;
  assert(Math.abs(same[0]) <= 1 && Math.abs(same[1]) <= 1, `opened where it was taken: not moved (${same})`);
  assert(
    east[0] < -40 && east[0] > -52 && east[1] === same[1],
    `opened 76 m further east: the picture moves west (${east})`,
  );
  eq(pictureShift(pic, [7.45, 46.949]), null, 'most of it would be off the screen: none');
});

finish('page_ui');

// Independent check of the browser stack after applying Rust effects.
function sharedDepth(a: readonly LayerEntry[], b: readonly LayerEntry[]): number {
  let i = 0;
  while (i < a.length && i < b.length && a[i].id === b[i].id) i++;
  return i;
}
