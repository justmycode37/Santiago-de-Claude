// DOM/page UI tests: history layers stack, map-bar pointer gestures, satellite reveal
// transitions, and tilejson first-tile/style preloading.
//   node apps/web/tests/test_page_ui.mts
import fs from 'node:fs';
import nodeAssert from 'node:assert/strict';
import type { Map as LibreMap, StyleSpecification } from 'maplibre-gl';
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
import { renderSatellite } from '../src/map-style.ts';
import { firstTiles, styleFiles } from '../src/tilejson.ts';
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
  // Every layer the new look's shell makes is in the list
  const dir = new URL('../src/shell/', import.meta.url),
    made = fs
      .readdirSync(dir)
      .flatMap((f) =>
        [...fs.readFileSync(new URL(f, dir), 'utf8').matchAll(/LAYERS\.kind\('([^']+)'/g)].map((m) => m[1]),
      );
  assert(made.length > 5 && made.every((k) => (LAYERS_OF_13 as readonly string[]).includes(k)), made.join());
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

await testAsync('satellite-reveal coverage, cancellation, reduced motion & error cleanup', async () => {
  let expanded = false,
    covered = false,
    loaded = false,
    moving = false,
    draws = 0,
    reduced = false,
    fadeDuration = 0,
    stopped = false;
  let fade: { onfinish?: () => void; cancel: () => void; finish: () => void };
  const handlers = new Map<string, (e?: object) => void>(),
    emit = (name: string, event?: object) => handlers.get(name)?.(event);
  const map = {
    getContainer: () => ({
      classList: {
        toggle: (_: string, on: boolean) => {
          expanded = on;
        },
        contains: () => expanded,
        remove: (n: string) => eq(n, 'satellite-loading'),
      },
    }),
    getCanvas: () => ({
      after: () => {
        covered = true;
      },
    }),
    on: (name: string, fn: () => void) => handlers.set(name, fn),
    off: (name: string) => handlers.delete(name),
    resize: () => assert(covered, 'resize while covered'),
    redraw: () => {},
    loaded: () => true,
    areTilesLoaded: () => loaded,
    isMoving: () => moving,
    getSource: (id: string) => id === 'imagery',
    isSourceLoaded: () => loaded,
  } as unknown as LibreMap;
  const doc = {
    createElement: () => ({
      style: {},
      setAttribute: () => {},
      getContext: () => ({ drawImage: () => {} }),
      animate(keyframes: { opacity: number[] }, options: { duration: number }) {
        assert(covered && !expanded && loaded, 'fade only when ready');
        deepEq(keyframes.opacity, [1, 0]);
        [fadeDuration, stopped] = [options.duration, false];
        return (fade = {
          cancel: () => {
            stopped = true;
          },
          finish: () => fade.onfinish!(),
        });
      },
      remove: () => {
        covered = false;
      },
    }),
  };

  await withGlobals({ document: doc, matchMedia: () => ({ matches: reduced }) }, async () => {
    const load = async (): Promise<StyleSpecification> => ({
      version: 8,
      sources: { imagery: { type: 'raster' } },
      layers: [],
    });
    const start = () => {
      const controller = new AbortController();
      return {
        controller,
        ready: renderSatellite(
          map,
          load,
          () => {
            draws++;
          },
          controller.signal,
        ),
      };
    };
    const clean = () => assert(handlers.size === 0 && !covered && !expanded, 'clean state');

    const late = start();
    late.controller.abort();
    await late.ready;
    eq(draws, 0);
    clean();

    const first = start();
    await Promise.resolve();
    assert(covered && expanded, 'covered & expanded');
    emit('idle');
    assert(covered && expanded, 'pending tile keeps cover');
    loaded = true;
    emit('idle');
    await Promise.resolve();
    assert(!expanded && covered, 'await render');
    moving = true;
    emit('render');
    assert(covered && fadeDuration >= 1000 && !handlers.has('render') && !handlers.has('idle'), 'slow dissolve');
    emit('movestart', {});
    assert(covered, 'auto movestart ignored');
    emit('movestart', { originalEvent: {} });
    assert(!covered, 'user pan releases');
    await first.ready;
    clean();

    reduced = true;
    const interrupted = start();
    await Promise.resolve();
    emit('idle');
    await Promise.resolve();
    emit('idle');
    assert(covered && fadeDuration <= 200, 'reduced motion dissolve');
    interrupted.controller.abort();
    await interrupted.ready;
    assert(stopped, 'abort cancels fade');
    clean();

    const reversed = start();
    await Promise.resolve();
    reversed.controller.abort();
    await reversed.ready;
    clean();

    const failed = start();
    await Promise.resolve();
    emit('error', { sourceId: 'other', error: new Error('unrelated') });
    await Promise.resolve();
    assert(covered, 'unrelated error ignored');
    emit('error', { sourceId: 'imagery', error: new Error('tile failed') });
    await nodeAssert.rejects(failed.ready, /tile failed/);
    clean();
  });
});

group('TileJSON firstTiles & styleFiles');
test('firstTiles XYZ/TMS/maxzoom/hidden layers and styleFiles sprites/fonts', () => {
  const T = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
  const style = {
    version: 8,
    sprite: 'https://example.ch/sprite/sprite',
    glyphs: 'https://example.ch/fonts/{fontstack}/{range}.pbf',
    sources: {
      base: { type: 'vector', tiles: [T], minzoom: 0, maxzoom: 14 },
      tms: { type: 'vector', tiles: ['https://t/{z}/{x}/{y}'], scheme: 'tms', maxzoom: 14 },
      old: { type: 'vector', url: 'https://example.ch/tiles.json' },
      photos: { type: 'raster', tiles: ['https://r/{z}/{x}/{y}'] },
    },
    layers: [
      { id: 'water', type: 'symbol', source: 'base', minzoom: 7, layout: { 'text-font': ['Frutiger Neue Italic'] } },
      {
        id: 'lake',
        type: 'symbol',
        source: 'base',
        minzoom: 9,
        layout: {
          'text-font': [
            'match',
            ['get', 'class'],
            'lake_elevation',
            ['literal', ['Frutiger Neue Italic']],
            ['literal', ['Frutiger Neue Regular']],
          ],
        },
      },
      {
        id: 'town',
        type: 'symbol',
        source: 'base',
        minzoom: 6,
        maxzoom: 12,
        layout: { 'text-font': ['Frutiger Neue Condensed Bold', 'Arial Unicode MS Regular'] },
      },
      {
        id: 'poi',
        type: 'symbol',
        source: 'base',
        minzoom: 16,
        layout: { 'text-font': ['Frutiger Neue Condensed Medium'] },
      },
      { id: 'road', type: 'line', source: 'base' },
      { id: 'rail', type: 'line', source: 'tms' },
    ],
  } as unknown as maplibregl.StyleSpecification;
  const at = (s: maplibregl.StyleSpecification, z = 13, hide?: (id: string) => boolean) =>
    firstTiles(s, [7.4474, 46.948], z, 390, 844, hide);
  const bern = at(style);
  const relief = {
    ...style,
    sources: { ...style.sources, relief: { type: 'vector', tiles: ['https://r/{z}/{x}/{y}.pbf'], maxzoom: 14 } },
    layers: [
      ...style.layers,
      { id: 'scree', type: 'fill', source: 'relief', minzoom: 11 },
      { id: 'old', type: 'fill', source: 'tms', maxzoom: 10 },
    ],
  } as unknown as maplibregl.StyleSpecification;
  const onlyLow = {
    ...relief,
    layers: relief.layers.filter((l) => !('source' in l) || l.source !== 'tms' || l.id === 'old'),
  } as maplibregl.StyleSpecification;
  deepEq(
    [bern.slice(0, 2), styleFiles(style, { from: 13, to: 15, pixelRatio: 2, sprite: true })],
    [
      [T.replace('{z}/{x}/{y}', '13/4265/2882'), T.replace('{z}/{x}/{y}', '13/4265/2883')],
      [
        'https://example.ch/sprite/sprite@2x.json',
        'https://example.ch/sprite/sprite@2x.png',
        'https://example.ch/fonts/Frutiger Neue Italic/0-255.pbf',
        'https://example.ch/fonts/Frutiger Neue Regular/0-255.pbf',
      ],
    ],
  );
  assert(
    bern.length === 4 &&
      bern[2] === 'https://t/13/4265/5309' &&
      at(style, 15).every((u) => u.includes('/14/')) &&
      at(style, 13.6)[0].includes('/14/') &&
      at(relief).some((u) => u.startsWith('https://r/')) &&
      !at(relief, 13, (id) => id === 'scree').some((u) => u.startsWith('https://r/')) &&
      !at(onlyLow).some((u) => u.startsWith('https://t/')) &&
      styleFiles(style, { from: 6, to: 6, pixelRatio: 1, sprite: true }).includes(
        'https://example.ch/fonts/Frutiger Neue Condensed Bold,Arial Unicode MS Regular/0-255.pbf',
      ) &&
      styleFiles(style, { from: 13, to: 15, pixelRatio: 1, sprite: false }).every((u) => u.includes('/fonts/')) &&
      styleFiles(style, { from: 13, to: 15, pixelRatio: 1, sprite: true })[0] ===
        'https://example.ch/sprite/sprite.json',
  );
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
