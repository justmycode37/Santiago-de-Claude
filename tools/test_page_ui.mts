// DOM/page UI tests: history layers stack, map-bar pointer gestures, satellite reveal
// transitions, and tilejson first-tile/style preloading.
//
//   node tools/test_page_ui.mts
import nodeAssert from 'node:assert/strict';
import type { Map as LibreMap, StyleSpecification } from 'maplibre-gl';
import {
  addressOf, arrive, isMark, planHistory, sharedDepth, type HistoryMark, type LayerEntry,
} from '../src/layer-rule.ts';
import { LAYERS } from '../src/layers.ts';
import { renderSatellite } from '../src/app/satellite-reveal.ts';
import { firstTiles, styleFiles } from '../src/tilejson.ts';
import { assert, deepEq, eq, finish, group, test, testAsync } from './test-util.mts';

// ─── History layers & LAYERS stack ──────────────────────────────────────────
group('History layers & stack');
test('planHistory, arrive, Back/Forward/reload/links, fuzzing, LAYERS stack & addressOf', () => {
  class Page {
    entries: HistoryMark[] = [{ pos: 0, floor: 0, layers: [] }];
    i = 0;
    stack: LayerEntry[] = [];
    reopenable = new Set(['plan', 'trip', 'settings', 'event', 'follow']);
    backs = 0;
    pushesAfterBack = 0;
    private wentBack = false;
    private n = 0;
    get at() { return this.entries[this.i]; }
    sync() {
      for (const op of planHistory(this.at, this.stack)) {
        if (op.op === 'back') {
          this.i -= op.n;
          this.backs++;
          this.wentBack = true;
        } else if (op.op === 'replace') {
          this.entries[this.i] = op.mark;
        } else {
          if (this.wentBack) this.pushesAfterBack++;
          this.entries.splice(this.i + 1);
          this.entries.push(op.mark);
          this.i++;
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
    back(n = 1) {
      if (this.i - n < 0) return false;
      this.go(-n);
      return true;
    }
    forward(n = 1) {
      if (this.i + n >= this.entries.length) return false;
      this.go(n);
      return true;
    }
    private go(d: number) {
      const was = this.at;
      this.i += d;
      const a = arrive(this.stack, was, this.at);
      if (a.kind === 'stale') {
        this.i -= a.n;
        return;
      }
      if (a.kind === 'close') this.stack.splice(this.stack.length - a.close);
      if (a.kind === 'reopen') {
        for (const e of a.open) {
          if (!this.reopenable.has(e.k)) break;
          this.stack.push(e);
        }
      }
      this.sync();
    }
    reload() {
      const kept: LayerEntry[] = [];
      for (const e of this.at.layers) {
        if (!this.reopenable.has(e.k)) break;
        kept.push(e);
      }
      this.stack = kept;
      this.sync();
    }
    kinds() { return this.stack.map((e) => e.k).join(' '); }
    consistent() {
      if (sharedDepth(this.at.layers, this.stack) !== this.stack.length || this.at.layers.length !== this.stack.length) {
        return false;
      }
      for (let j = 1; j <= this.i; j++) {
        const a = this.entries[j - 1];
        const b = this.entries[j];
        if (
          b.layers.length > b.floor
          && (b.layers.length !== a.layers.length + 1 || sharedDepth(a.layers, b.layers) !== a.layers.length)
        ) return false;
      }
      return true;
    }
    history() {
      return this.entries.slice(0, this.i + 1).map((m) => m.layers.map((e) => e.k).join('+') || 'map').join(' | ');
    }
  }
  const act = (p: Page, f: () => void) => {
    f();
    p.sync();
  };
  const openAll = (p: Page, ...ks: (string | [string, unknown])[]) => {
    for (const k of ks) {
      act(p, () => (Array.isArray(k) ? p.open(k[0], k[1]) : p.open(k)));
    }
  };
  const run = (steps: (p: Page) => void) => {
    const p = new Page();
    steps(p);
    return p;
  };

  const p = new Page();
  openAll(p, 'search');
  eq(p.history(), 'map | search');
  act(p, () => {
    p.close('search');
    p.open('plan');
  });
  assert(p.history() === 'map | plan' && p.backs === 0, 'swap search->plan');
  openAll(p, 'trip', ['step', 2], ['step', 3]);
  assert(p.history() === 'map | plan | plan+trip | plan+trip+step' && p.at.layers[2].d === 3, 'step rewrite');
  const order: string[] = [];
  while (p.stack.length) {
    p.back();
    order.push(p.kinds() || 'map');
  }
  assert(order.join(' / ') === 'plan trip / plan / map' && p.i === 0 && !p.back(), 'back to root');

  const opened = (q: Page) => openAll(q, 'plan', 'trip', 'time');
  const a = run((q) => { opened(q); q.back(); });
  const b = run((q) => { opened(q); act(q, () => q.close('time')); });
  assert(a.history() === b.history() && a.kinds() === b.kinds(), 'close matches back');

  const c = run((q) => { opened(q); q.back(3); });
  const d = run((q) => { opened(q); act(q, () => q.close('plan')); });
  assert(c.history() === d.history() && d.kinds() === '' && d.pushesAfterBack === 0 && d.consistent(), 'close root');

  const e = run((q) => { opened(q); q.back(); act(q, () => q.close('trip')); });
  assert(e.kinds() === 'plan' && e.history() === 'map | plan' && e.consistent() && e.back() && e.kinds() === '' && !e.back(), 'mixed back+close');

  const p2 = run((q) => openAll(q, 'plan', 'trip', ['step', 1]));
  act(p2, () => p2.close('trip'));
  assert(
    p2.kinds() === 'plan' && p2.history() === 'map | plan' && p2.forward()
      && p2.kinds() === 'plan trip' && (!p2.forward() || p2.kinds() === 'plan trip') && p2.consistent(),
    'inner close + forward',
  );

  const p3 = run((q) => openAll(q, 'plan', 'trip', 'settings'));
  p3.back();
  p3.back();
  eq(p3.kinds(), 'plan');
  p3.forward();
  eq(p3.kinds(), 'plan trip');
  p3.forward();
  eq(p3.kinds(), 'plan trip settings');

  const s = run((q) => openAll(q, 'plan', 'search'));
  s.back();
  s.forward();
  assert(s.kinds() === 'plan' && s.i === 1 && s.consistent(), 'non-reopenable forward');

  const t = run((q) => openAll(q, ['plan', 'A'], 'settings'));
  t.back();
  t.back();
  openAll(t, 'event');
  eq(t.history(), 'map | event');

  const swapPop = run((q) => {
    openAll(q, 'search');
    act(q, () => {
      q.close('search');
      q.open('popup');
    });
  });
  eq(swapPop.history(), 'map | popup');

  const pr = run((q) => openAll(q, 'plan', 'trip', 'follow', 'popup'));
  pr.reload();
  assert(
    pr.kinds() === 'plan trip follow' && pr.history() === 'map | plan | plan+trip | plan+trip+follow'
      && pr.back() && pr.kinds() === 'plan trip',
    'reload',
  );

  const lnk = new Page();
  lnk.stack = [{ k: 'plan', id: 'p' }, { k: 'trip', id: 't' }];
  lnk.sync();
  assert(
    lnk.history() === 'map | plan | plan+trip' && lnk.back() && lnk.kinds() === 'plan'
      && lnk.back() && lnk.kinds() === '' && !lnk.back(),
    'deep link',
  );

  const fl = new Page();
  fl.entries = [{ pos: 0, floor: 1, layers: [{ k: 'settings', id: 's' }] }];
  fl.stack = fl.entries[0].layers.slice();
  openAll(fl, 'language');
  act(fl, () => fl.close('language'));
  eq(fl.history(), 'settings');
  act(fl, () => fl.close('settings'));
  assert(fl.history() === 'map' && fl.i === 0, 'floor close');

  let seed = 7;
  let bad = 0;
  const rnd = (n: number) => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return seed % n;
  };
  const KINDS = ['search', 'plan', 'trip', 'step', 'popup', 'time', 'settings', 'event', 'follow'];
  for (let r = 0; r < 200; r++) {
    const q = new Page();
    for (let st = 0; st < 25; st++) {
      const roll = rnd(10);
      if (roll < 4) act(q, () => q.open(KINDS[rnd(KINDS.length)], rnd(3)));
      else if (roll < 6 && q.stack.length) act(q, () => q.close(q.stack[rnd(q.stack.length)].k));
      else if (roll < 7 && q.stack.length > 1) {
        act(q, () => {
          const k = q.stack.at(-1)!.k;
          q.close(k);
          q.open(KINDS[rnd(KINDS.length)]);
        });
      } else if (roll < 9) q.back();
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
  const L = (k: string) => LAYERS.kind(k, { close: () => { shut.push(k); } });
  const ski = L('t-ski');
  const mtb = L('t-mtb');
  const settings = L('t-settings');
  ski.open();
  mtb.open();
  ski.out();
  ski.open();
  assert(LAYERS.top() === 't-ski' && mtb.isOpen() && shut.length === 0, 'out then open');
  mtb.out();
  ski.close();
  mtb.open();
  settings.open();
  LAYERS.drop('t-mtb');
  assert(!mtb.isOpen() && LAYERS.top() === 't-settings' && shut.join() === 't-ski,t-mtb', 'drop keeps above');
  settings.close();

  const pd = run((q) => openAll(q, 'mtb', 'settings'));
  act(pd, () => pd.stack.splice(0, 1));
  assert(pd.history() === 'map | settings' && pd.consistent() && pd.pushesAfterBack === 0, 'dropped history');

  assert(
    isMark({ pos: 3, floor: 0, layers: [{ k: 'plan', id: 'a' }] })
      && !isMark({ pos: 0, floor: 2, layers: [] }) && !isMark(null) && !isMark({ onboardingDemo: true }),
    'isMark',
  );
  const ours = ['from', 'to', 't', 'arr', 'o', 'j', 'go'];
  const plan: LayerEntry = { k: 'plan', id: 'a', q: { to: 'Bern~46.94897,7.43913~st:8507000', t: '2026-11-29T14:30' } };
  eq(
    addressOf('/Santiago-de-Claude/', '?dev&kante=http%3A%2F%2Flocalhost%3A8080&to=old', [plan, { k: 'settings', id: 'b', h: 'settings' }], ours),
    '/Santiago-de-Claude/?dev&kante=http%3A%2F%2Flocalhost%3A8080&to=Bern~46.94897,7.43913~st:8507000&t=2026-11-29T14:30#settings',
  );
  eq(addressOf('/x/', '?to=a&j=b', [], ours), '/x/');
});

// ─── Map bar pointer gestures ───────────────────────────────────────────────
group('Map bar & satellite reveal');
await testAsync('map-bar swipes, holds, cancellation, touch taps & keyboard', async () => {
  class Button extends EventTarget {
    classes = new Set<string>();
    classList = {
      contains: (s: string) => this.classes.has(s),
      add: (s: string) => this.classes.add(s),
      remove: (...names: string[]) => names.forEach((s) => this.classes.delete(s)),
      toggle: (s: string, on: boolean) => (on ? this.classes.add(s) : this.classes.delete(s)),
    };
    style = { setProperty() {}, removeProperty() {} };
    attrs = new Map<string, string>();
    getAttribute(k: string) { return this.attrs.get(k); }
    setAttribute(k: string, v: string) { this.attrs.set(k, v); }
    querySelector() { return new Button(); }
    getBoundingClientRect() { return { left: 20, width: 300 }; }
    setPointerCapture() {}
    click() { this.send('click', 0, 0, 0); }
    send(type: string, x = 0, y = 0, detail = 1, pointerType = 'mouse') {
      const ev = Object.assign(new Event(type), {
        pointerId: 1, pointerType, isPrimary: true, button: 0, clientX: x, clientY: y, detail,
      });
      this.dispatchEvent(ev);
    }
  }
  const g = globalThis as unknown as Record<string, unknown>;
  const body = new Button();
  const menu = new Button();
  const barSatellite = new Button();
  const menuBtn = new Button();
  const settingsBtn = new Button();
  const settingsPage = new Button();
  const mapTopics = new Button();
  const topic = new Button();
  const manage = new Button();
  const buttons = { menu, barSatellite, menuBtn, settingsBtn, settingsPage, mapTopics };
  g.document = {
    body,
    getElementById: (id: keyof typeof buttons) => buttons[id],
    elementFromPoint: (x: number, y: number) => ({
      closest: () => (y > -50 ? null : x > 240 && y < -130 ? manage : topic),
    }),
  };
  try {
    const { startMapBar, showBarView } = await import('../src/app/map-bar.ts');
    const choices: string[] = [];
    let preview: string | null = null;
    let clicks = 0;
    let dismissals = 0;
    let changes = 0;
    let opened = 0;
    topic.addEventListener('click', () => changes++);
    manage.addEventListener('click', () => opened++);
    startMapBar({
      dismissTopics: () => dismissals++,
      preview: (view) => { preview = view; },
      select: (target) => {
        choices.push(target);
        settingsPage.classList.toggle('open', target === 'settings');
        if (target !== 'settings' && target !== 'topics') showBarView(target === 'satellite');
      },
    });
    menuBtn.addEventListener('click', () => clicks++);
    settingsBtn.addEventListener('click', () => clicks++);
    body.classList.add('map-bar');
    showBarView(false);

    const drag = (tab: Button, dx: number, dy = 0, cancel = false) => {
      const before = choices.length;
      const x = tab === barSatellite ? 70 : tab === menuBtn ? 170 : 270;
      tab.send('pointerdown', x);
      tab.send('pointermove', x + dx, dy);
      eq(choices.length, before);
      tab.send(cancel ? 'pointercancel' : 'pointerup', x + dx, dy);
      if (!cancel) tab.send('click');
      assert(
        !menu.classes.has('dragging') && !menu.classes.has('pulling')
          && !settingsPage.classes.has('bar-preview') && preview === null,
        'drag cleaned',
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
    drag(settingsBtn, -190);
    drag(barSatellite, 210);
    drag(settingsBtn, -95);
    deepEq(choices, ['map', 'satellite', 'map', 'settings', 'satellite', 'settings', 'map']);

    drag(menuBtn, 2, -55);
    eq(choices.at(-1), 'topics');
    drag(menuBtn, 3, -16);
    drag(menuBtn, 35, 60);
    drag(menuBtn, -64, 0, true);
    drag(menuBtn, 95, 0, true);
    assert(choices.length === 8 && clicks === 0 && menuBtn.classes.has('selected'), 'swipes & cancels');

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
      await new Promise((r) => setTimeout(r, 330));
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

    await hold();
    menuBtn.send('pointermove', 170, -80);
    menuBtn.send('pointerup', 170, 0);
    await hold();
    menuBtn.send('pointermove', 170, -80);
    menuBtn.send('pointercancel');
    assert(changes === 1 && dismissals === 4 && !menu.classes.has('pulling'), 'cancelled holds');

    await hold();
    menuBtn.send('pointermove', 187, -9);
    menuBtn.send('pointermove', 229, -35);
    menuBtn.send('pointerup', 285, -73);
    assert(changes === 2 && !settingsPage.classes.has('open'), 'diagonal drag hits topic');
  } finally {
    delete g.document;
  }
});

await testAsync('satellite-reveal coverage, cancellation, reduced motion & error cleanup', async () => {
  const g = globalThis as unknown as Record<string, unknown>;
  let expanded = false;
  let covered = false;
  let loaded = false;
  let moving = false;
  let draws = 0;
  let reduced = false;
  let fadeDuration = 0;
  let stopped = false;
  let fade: { onfinish?: () => void; cancel: () => void; finish: () => void };
  const handlers = new Map<string, (e?: object) => void>();
  const emit = (name: string, event?: object) => handlers.get(name)?.(event);
  const map = {
    getContainer: () => ({
      classList: {
        toggle: (_: string, on: boolean) => { expanded = on; },
        contains: () => expanded,
        remove: (n: string) => eq(n, 'satellite-loading'),
      },
    }),
    getCanvas: () => ({ after() { covered = true; } }),
    on: (name: string, fn: () => void) => handlers.set(name, fn),
    off: (name: string) => handlers.delete(name),
    resize() { assert(covered, 'resize while covered'); },
    redraw() {},
    loaded: () => true,
    areTilesLoaded: () => loaded,
    isMoving: () => moving,
    getSource: (id: string) => id === 'imagery',
    isSourceLoaded: () => loaded,
  } as unknown as LibreMap;
  g.matchMedia = () => ({ matches: reduced });
  g.document = {
    createElement: () => ({
      style: {},
      setAttribute() {},
      getContext: () => ({ drawImage() {} }),
      animate(keyframes: { opacity: number[] }, options: { duration: number }) {
        assert(covered && !expanded && loaded, 'fade only when ready');
        deepEq(keyframes.opacity, [1, 0]);
        fadeDuration = options.duration;
        stopped = false;
        fade = {
          cancel() { stopped = true; },
          finish() { fade.onfinish!(); },
        };
        return fade;
      },
      remove() { covered = false; },
    }),
  };
  try {
    const load = async (): Promise<StyleSpecification> => ({
      version: 8, sources: { imagery: { type: 'raster' } }, layers: [],
    });
    const start = () => {
      const controller = new AbortController();
      return { controller, ready: renderSatellite(map, load, () => { draws++; }, controller.signal) };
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
  } finally {
    delete g.document;
    delete g.matchMedia;
  }
});

// ─── TileJSON preload ───────────────────────────────────────────────────────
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
            'match', ['get', 'class'], 'lake_elevation',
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
      { id: 'poi', type: 'symbol', source: 'base', minzoom: 16, layout: { 'text-font': ['Frutiger Neue Condensed Medium'] } },
      { id: 'road', type: 'line', source: 'base' },
      { id: 'rail', type: 'line', source: 'tms' },
    ],
  } as unknown as maplibregl.StyleSpecification;

  const bern = firstTiles(style, [7.4474, 46.948], 13, 390, 844);
  deepEq(bern.slice(0, 2), [T.replace('{z}/{x}/{y}', '13/4265/2882'), T.replace('{z}/{x}/{y}', '13/4265/2883')]);
  assert(bern.length === 4 && bern[2] === 'https://t/13/4265/5309', 'TMS row');
  assert(
    firstTiles(style, [7.4474, 46.948], 15, 390, 844).every((u) => u.includes('/14/'))
      && firstTiles(style, [7.4474, 46.948], 13.6, 390, 844)[0].includes('/14/'),
    'zoom clamp & round',
  );

  const relief = {
    ...style,
    sources: { ...style.sources, relief: { type: 'vector', tiles: ['https://r/{z}/{x}/{y}.pbf'], maxzoom: 14 } },
    layers: [
      ...style.layers,
      { id: 'scree', type: 'fill', source: 'relief', minzoom: 11 },
      { id: 'old', type: 'fill', source: 'tms', maxzoom: 10 },
    ],
  } as unknown as maplibregl.StyleSpecification;
  assert(firstTiles(relief, [7.4474, 46.948], 13, 390, 844).some((u) => u.startsWith('https://r/')), 'shown relief');
  assert(
    !firstTiles(relief, [7.4474, 46.948], 13, 390, 844, (id) => id === 'scree').some((u) => u.startsWith('https://r/')),
    'hidden relief',
  );
  const onlyLow = {
    ...relief,
    layers: relief.layers.filter((l) => !('source' in l) || l.source !== 'tms' || l.id === 'old'),
  } as maplibregl.StyleSpecification;
  assert(!firstTiles(onlyLow, [7.4474, 46.948], 13, 390, 844).some((u) => u.startsWith('https://t/')), 'out-of-zoom layer');

  const files = styleFiles(style, { from: 13, to: 15, pixelRatio: 2, sprite: true });
  deepEq(files.slice(0, 2), ['https://example.ch/sprite/sprite@2x.json', 'https://example.ch/sprite/sprite@2x.png']);
  deepEq(files.slice(2), [
    'https://example.ch/fonts/Frutiger Neue Italic/0-255.pbf',
    'https://example.ch/fonts/Frutiger Neue Regular/0-255.pbf',
  ]);
  const z6 = styleFiles(style, { from: 6, to: 6, pixelRatio: 1, sprite: true });
  assert(
    z6.includes('https://example.ch/fonts/Frutiger Neue Condensed Bold,Arial Unicode MS Regular/0-255.pbf'),
    'joined font stack',
  );
  assert(styleFiles(style, { from: 13, to: 15, pixelRatio: 1, sprite: false }).every((u) => u.includes('/fonts/')), 'no sprite');
  eq(styleFiles(style, { from: 13, to: 15, pixelRatio: 1, sprite: true })[0], 'https://example.ch/sprite/sprite.json');
});

finish('page_ui');
