// Extension host, slots, start-time, MTB, Ski, Ski busyness, Hiking, and Python build_mtb/build_ski tests.
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as MTB from '../src/extensions/mtb/route.ts';
import type {
  Difficulty,
  History as MtbHistory,
  Kept,
  Kind as MtbKind,
  MtbArea,
  Prefs as MtbPrefs,
  Stretch,
  Tracker as MtbTracker,
  Trail,
} from '../src/extensions/mtb/route.ts';
import * as SKI from '../src/extensions/ski/route.ts';
import type { AreaMaps, PisteMap, RadarLift, RadarResort } from '../src/extensions/ski/route.ts';
import * as DAY from '../src/extensions/ski/day.ts';
import * as SC from '../src/extensions/sport-core.ts';
import type {
  History as SkiHistory,
  LngLat as ExtLL,
  SkiArea,
  SkiLift as Lift,
  Tracker as SkiTracker,
} from '../src/extensions/sport-core.ts';
import { Bikes } from '../src/kante-api.ts';
import * as HK from '../src/extensions/hiking/hikes.ts';
import * as HP from '../src/extensions/hiking/progress.ts';
import { cumKm, offset, pointAtKm } from '../src/geo.ts';
import { fromSwiss, nextDay, swissParts } from '../src/swiss-time.ts';
import type { Fix } from '../src/gps-filter.ts';
import {
  SRC_URL,
  anyProxy,
  assert,
  eq,
  finish,
  group,
  loadMod,
  memStorage,
  nothing,
  settle,
  stubExports,
  test,
  testAsync,
  tick,
  withGlobals,
  withMocks,
} from './test-util.mts';

const relNear = (x: number, want: number, share = 0.03) => Math.abs(x / want - 1) <= share,
  dLat = 1 / 111_195,
  lonM = dLat / Math.cos((46 * Math.PI) / 180);
const keys = (d: Record<string, unknown>) => Object.keys(d).join(),
  mkRnd =
    (seed = 7919) =>
    () =>
      (seed = (seed * 16807) % 2147483647) / 2147483647;
const kindsOf = (r: { legs: { kind: string; name?: string }[] } | null | undefined) =>
  r
    ? r.legs
        .filter((l) => l.kind !== 'walk')
        .map((l) => l.kind + ':' + l.name)
        .join(' ')
    : 'none';
type FixOpt = { side?: number; jitter?: number; acc?: number; speed?: number; simulated?: boolean };
const mkFixes = (from: ExtLL, to: ExtLL, ms: number, o: FixOpt = {}): Fix[] => {
  const n = Math.floor(SC.distM(from, to) / ms);
  return Array.from({ length: n + 1 }, (_, i) => ({
    ll: [
      from[0] + ((to[0] - from[0]) * i) / n + (i % 2 ? 1 : -1) * (o.side || 0) * lonM,
      from[1] + ((to[1] - from[1]) * i) / n + (i % 2 ? 1 : -1) * (o.jitter || 0) * dLat,
    ] as ExtLL,
    acc: o.acc ?? 5,
    t: 1e12 + i * 1000,
    speed: o.speed ?? null,
    simulated: o.simulated,
  }));
};
const runTrack = <A, H extends Record<string, unknown>, X>(
  trackFn: (st: { last: null }, a: A, f: Fix) => X | null,
  addFn: (h: H, d: string, x: X) => void,
  fs: Fix[],
  a: A,
): H => {
  const st = { last: null },
    h = {} as H;
  for (const f of fs) {
    const x = trackFn(st, a, f);
    if (x) addFn(h, '2026-12-12', x);
  }
  return h;
};
const checkRealAreas = <
  A extends { b: [number, number, number, number]; lifts: { c: ExtLL[] }[]; places: { c: ExtLL }[] },
>(
  dir: string,
  liftScore: (c: ExtLL[]) => number,
  routeFn: (d: A, a: ExtLL, b: ExtLL) => unknown,
  optsFn: (d: A, a: ExtLL, b: ExtLL) => { hardest: unknown; legs: { kind: string; m: number }[] }[],
  walkLim: number,
) => {
  const areas: { id: string; n: string }[] = JSON.parse(fs.readFileSync(`${dir}/areas.json`, 'utf8'));
  const all = new Map(areas.map((a) => [a.id, JSON.parse(fs.readFileSync(`${dir}/${a.id}.json`, 'utf8')) as A]));
  let routed = 0,
    asked = 0,
    ms = 0,
    longWalks = 0,
    twins = 0;
  for (const data of all.values()) {
    const lift = [...data.lifts].sort((x, y) => liftScore(y.c) - liftScore(x.c))[0];
    for (const p of data.places.slice(0, 3)) {
      const t = (asked++, performance.now());
      if (routeFn(data, lift.c[0], p.c)) routed++;
      ms = Math.max(ms, performance.now() - t);
      const opts = optsFn(data, lift.c[0], p.c);
      for (const r of opts) longWalks += r.legs.filter((l) => l.kind === 'walk' && l.m > walkLim).length;
      twins += opts.length - new Set(opts.map((r) => r.hardest)).size;
    }
  }
  assert(areas.length > 100 && routed > asked * 0.7 && !longWalks && !twins && ms < 1500, dir);
  return { all, boxes: [...all].map(([id, d]) => ({ id, b: d.b })) };
};

group('Extension host, slots & start-time');
const EXT_URL = new URL('../src/extensions/', import.meta.url);
const [{ createHost, EXTENSIONS_KEY }, { useBackend }, { SLOTS }] = await Promise.all([
  loadMod('host.ts', EXT_URL),
  loadMod('../store.ts', EXT_URL),
  loadMod('slots.ts', EXT_URL),
]);
const savedOf = (s: { getItem(k: string): string | null }) => JSON.parse(s.getItem(EXTENSIONS_KEY.name) || 'null');
const chipsOf = (id: string) => SLOTS.list('search.categories').filter((c: { key?: string }) => c.key === id).length;
const rejects = (p: Promise<unknown>) =>
    p.then(
      () => false,
      () => true,
    ),
  chip = (id: string) => ({ key: id, label: id, icon: { color: '', svg: '' } });
const silent = async <T,>(fn: () => T | Promise<T>): Promise<T> => {
  const ce = console.error;
  console.error = nothing;
  try {
    return await fn();
  } finally {
    console.error = ce;
  }
};
const mkAddon = (id: string, extra: Record<string, unknown> = {}, activate?: (ctx: any) => void | Promise<void>) => {
  const log: string[] = [];
  let loads = 0;
  const mod = {
    activate:
      activate ||
      ((ctx: any) => {
        log.push('activate');
        ctx.contribute('search.categories', chip(id));
        ctx.onDispose(() => log.push('dispose 1'));
        ctx.onDispose(() => log.push('dispose 2'));
      }),
  };
  return {
    manifest: {
      id,
      name: id,
      summary: '',
      description: '',
      version: '1',
      icon: { path: '', color: '' },
      load: () => (loads++, Promise.resolve(mod)),
      ...extra,
    },
    log,
    mod,
    loads: () => loads,
  };
};
type HostOpts = {
  storage?: unknown;
  existing?: boolean;
  kante?: { base: string; ok: boolean; features: string[] };
  webgl?: boolean;
  download?: () => Promise<void>;
  attach?: (...a: unknown[]) => Promise<() => void>;
};
const mkHost = (catalog: unknown[], o: HostOpts = {}) => {
  const kante = o.kante || { base: 'https://engine.test', ok: true, features: [] },
    meta = new Set<() => void>();
  useBackend(o.storage || memStorage());
  const h = createHost({
    catalog,
    existingDevice: () => !!o.existing,
    kante: {
      get base() {
        return kante.base;
      },
      ok: () => kante.ok,
      has: (f: string) => kante.features.includes(f),
    },
    onKanteMeta: (fn: () => void) => (meta.add(fn), () => meta.delete(fn)),
    device: { webgl: () => o.webgl !== false, camera: () => true, secureContext: () => true },
    downloadAssets: o.download || (() => Promise.resolve()),
    attachAssets: o.attach || (() => Promise.resolve(nothing)),
  });
  return { h, meta: () => meta.forEach((fn) => fn()), kante };
};
const startH = async (catalog: unknown[], o?: HostOpts) => ((t) => t.h.start().then(() => t))(mkHost(catalog, o));
const start1 = async (
  id: string,
  extra: Record<string, unknown> = {},
  o?: HostOpts,
  act?: (ctx: any) => void | Promise<void>,
) => ((a) => startH([a.manifest], o).then((t) => ({ a, ...t })))(mkAddon(id, extra, act));

await testAsync(
  'host lifecycle: new/existing device, install/toggle/uninstall, failures, abort, requirements, Kante, tabs, private storage, assets',
  async () => {
    const st1 = memStorage(),
      { a: a1, h: h1 } = await start1('n1', {}, { storage: st1 });
    assert(
      !h1.get('n1')!.installed &&
        h1.get('n1')!.status === 'available' &&
        !a1.loads() &&
        !(await startH([a1.manifest], { storage: st1, existing: true })).h.get('n1')!.installed,
    );
    eq(savedOf(st1), { v: 1, on: {} });
    const { h: hu } = await startH([mkAddon('u1').manifest, mkAddon('u2').manifest], { existing: true });
    const uOk = hu.isOn('u1') && hu.isOn('u2') && chipsOf('u1') === 1 && chipsOf('u2') === 1;
    await Promise.all([hu.uninstall('u1'), hu.uninstall('u2')]);
    const stg = memStorage(),
      { a: g1, h: hg } = await start1('g1', {}, { storage: stg });
    let changes = 0,
      fail = true,
      release!: () => void,
      aborted = false,
      attached = 0,
      failCode = true,
      loaded!: () => void;
    hg.onChange(() => changes++);
    await hg.install('g1');
    const gOn = hg.isOn('g1') && chipsOf('g1') === 1 && savedOf(stg).on.g1 === true && changes >= 2;
    await hg.setEnabled('g1', false);
    const gOff =
      !chipsOf('g1') &&
      hg.get('g1')!.status === 'off' &&
      g1.log.join() === 'activate,dispose 2,dispose 1' &&
      savedOf(stg).on.g1 === false;
    await hg.setEnabled('g1', true).then(() => hg.setEnabled('g1', true));
    const gRe = chipsOf('g1') === 1;
    await hg.uninstall('g1');
    const gUn = !chipsOf('g1') && !hg.get('g1')!.installed && !('g1' in savedOf(stg).on);
    const { h: hd } = await start1('d1', {}, { download: () => Promise.reject(new Error('offline')) });
    const dOk = (await rejects(hd.install('d1'))) && !hd.get('d1')!.installed && hd.get('d1')!.status === 'available';
    const stf = memStorage(),
      { h: hf } = await start1('f1', {}, { storage: stf }, (ctx) => {
        ctx.contribute('search.categories', chip('f1'));
        if (fail) throw new Error('broken');
      });
    await silent(() => hf.install('f1'));
    const fBad =
      hf.get('f1')!.status === 'failed' &&
      hf.get('f1')!.note === 'broken' &&
      !chipsOf('f1') &&
      savedOf(stf).on.f1 === true;
    fail = false;
    await hf.retry('f1');
    const fOk = hf.isOn('f1') && chipsOf('f1') === 1;
    await hf.uninstall('f1');
    const gate = new Promise<void>((r) => {
        release = r;
      }),
      { a: s1, h: hs } = await start1('s1', {}, {}, async (ctx) => {
        await gate;
        aborted = ctx.signal.aborted;
        ctx.contribute('search.categories', chip('s1'));
        ctx.onDispose(() => s1.log.push('late'));
      });
    const inst = hs.install('s1');
    await settle();
    const sStarting = hs.get('s1')!.status === 'starting',
      off = hs.setEnabled('s1', false);
    release();
    await Promise.all([inst, off]);
    const sOk = sStarting && aborted && !chipsOf('s1') && s1.log.includes('late') && hs.get('s1')!.status === 'off';
    await hs.uninstall('s1');
    const { a: w1, h: hw } = await start1('w1', { requires: { webgl: true } }, { webgl: false });
    const wOk =
      hw.get('w1')!.status === 'unsupported' &&
      /3D/.test(hw.get('w1')!.note || '') &&
      (await rejects(hw.install('w1'))) &&
      !hw.get('w1')!.installed &&
      !w1.loads();
    const k1 = mkAddon('k1', {
      kante: { needs: [{ feature: 'due', for: 'what is due' }], uses: [{ feature: 'formation', for: 'coaches' }] },
    });
    const { h: hoff } = await startH([k1.manifest], { existing: true, kante: { base: '', ok: false, features: [] } });
    const tk = await startH([k1.manifest], {
      existing: true,
      kante: { base: 'https://engine.test', ok: false, features: [] },
    });
    const kInit =
      hoff.get('k1')!.status === 'blocked' &&
      /switched off/.test(hoff.get('k1')!.note || '') &&
      hoff.kanteState('formation') === 'off' &&
      tk.h.get('k1')!.status === 'waiting' &&
      tk.h.kanteState('due') === 'unknown';
    await (([tk.kante.ok, tk.kante.features] = [true, ['formation']]), tk.meta(), settle());
    const kBlk = tk.h.get('k1')!.status === 'blocked' && /what is due/.test(tk.h.get('k1')!.note || '');
    await ((tk.kante.features = ['due', 'formation']), tk.meta(), settle());
    const kOk = kInit && kBlk && tk.h.isOn('k1') && tk.h.kanteState('formation') === 'on';
    await tk.h.uninstall('k1');
    const tms = [mkAddon('t1').manifest, mkAddon('t2').manifest],
      stt = memStorage();
    const [{ h: tab1 }, { h: tab2 }] = await Promise.all([
      startH(tms, { storage: stt, existing: true }),
      startH(tms, { storage: stt, existing: true }),
    ]);
    await tab1.uninstall('t2').then(() => tab2.setEnabled('t1', false));
    const tSaved = !('t2' in savedOf(stt).on) && savedOf(stt).on.t1 === false;
    await tab2.sync();
    const tOk = tSaved && !tab2.get('t2')!.installed && tab2.get('t2')!.status === 'available';
    await tab1.uninstall('t1').then(() => tab2.sync());
    const tq = await start1(
      'q1',
      { kante: { needs: [{ feature: 'due', for: 'what is due' }] } },
      { existing: true, kante: { base: 'https://engine.test', ok: false, features: [] } },
    );
    const qoff = tq.h.setEnabled('q1', false);
    await (([tq.kante.ok, tq.kante.features] = [true, ['due']]), tq.meta(), qoff.then(() => settle()));
    const qOk = !tq.h.isOn('q1') && tq.h.get('q1')!.status === 'off';
    await tq.h.uninstall('q1');
    const no = () => {
        throw new Error('no');
      },
      { h: hp } = await start1('p1', {}, { storage: { getItem: no, setItem: no, removeItem: no } });
    await hp.install('p1');
    const pOk = hp.isOn('p1');
    await hp.uninstall('p1');
    const order: string[] = [],
      ap = mkAddon('pa1', {
        load: () => (
          order.push('code'),
          failCode
            ? Promise.reject(new Error('no code'))
            : new Promise((r) => {
                loaded = () => r(ap.mod);
              })
        ),
      });
    const { h: hap } = await startH([ap.manifest], {
      existing: true,
      attach: () => (
        order.push('assets'),
        attached++,
        Promise.resolve(() => {
          attached--;
        })
      ),
    });
    const pFail = hap.get('pa1')!.status === 'failed' && hap.get('pa1')!.note === 'no code' && !attached;
    [failCode, order.length] = [false, 0];
    const on = hap.retry('pa1');
    await tick();
    eq(order, ['assets', 'code']);
    const pWait = !ap.log.length;
    await (loaded(), on);
    const pOn = hap.isOn('pa1') && attached === 1 && ap.log[0] === 'activate';
    await hap.uninstall('pa1');
    assert(
      uOk &&
        gOn &&
        gOff &&
        gRe &&
        gUn &&
        dOk &&
        fBad &&
        fOk &&
        sOk &&
        wOk &&
        kOk &&
        tOk &&
        qOk &&
        pOk &&
        pFail &&
        pWait &&
        pOn &&
        !attached,
    );
  },
);

await testAsync(
  'back online: an add-on that failed for lack of a connection starts by itself, no other does',
  async () => {
    const { LoadError } = await loadMod('../lazy.ts', EXT_URL),
      why: Record<string, Error | null> = {},
      tries: Record<string, number> = {};
    const add = (id: string) =>
      mkAddon(id, {}, async (ctx) => {
        tries[id] = (tries[id] || 0) + 1;
        await settle();
        if (why[id]) throw why[id];
        ctx.contribute('search.categories', chip(id));
      }).manifest;
    const ids = ['o1', 'o2', 'o3', 'o4', 'o5'],
      lost = new LoadError('areas.json', 'offline');
    Object.assign(why, { o1: lost, o2: lost, o3: lost, o4: new TypeError('a bug'), o5: null });
    await silent(async () => {
      const { h } = await startH(ids.map(add), { existing: true }),
        seen = () => ids.map((id) => h.get(id)!.status);
      eq(seen(), ['failed', 'failed', 'failed', 'failed', 'on']);
      await h.online();
      eq([seen()[0], tries.o1, tries.o4, tries.o5], ['failed', 2, 1, 1], 'still no answer: one more try, not a loop');
      await Promise.all([h.setEnabled('o2', false), h.uninstall('o3')]);
      Object.assign(why, { o1: null, o2: null, o3: null, o4: null });
      await h.online();
      eq(
        [seen(), tries],
        [['on', 'off', 'available', 'failed', 'on'], { o1: 3, o2: 2, o3: 2, o4: 1, o5: 1 }],
        'switched off, removed or broken: left alone',
      );
      await h.online();
      eq([tries.o1, chipsOf('o1')], [3, 1], 'on: not started twice');
      await h.setEnabled('o1', false);
      why.o1 = lost;
      const starting = h.setEnabled('o1', true);
      await Promise.resolve();
      const again = h.online(); // (the connection comes back while the start that fails for lack of it is still under way)
      await tick();
      why.o1 = null;
      await Promise.all([starting, again]);
      eq(h.get('o1')!.status, 'on', 'back while it was starting');
      for (const id of ids) await h.uninstall(id);
    });
  },
);

await testAsync('links, SLOTS render/onChange/emit/forget, and start-time.ts', async () => {
  const hl = mkHost([mkAddon('l1', { links: ['#event/'] }).manifest]).h;
  let heard = 0;
  const stop = SLOTS.onChange('journey.actions', () => heard++),
    rm1 = SLOTS.add('journey.actions', () => {
      throw new Error('bad');
    });
  const rm2 = SLOTS.add('journey.actions', () => null),
    out = await silent(() => SLOTS.render('journey.actions', (fn: () => unknown) => fn()));
  for (const fn of [rm1, rm1, rm2, stop]) fn();
  SLOTS.forget('journey.planned');
  const early: unknown[] = [],
    late: unknown[] = [],
    before: unknown[] = [],
    after: unknown[] = [];
  const c1 = SLOTS.add('journey.planned', (v: unknown) => early.push(v));
  for (const req of [1, 2]) SLOTS.emit('journey.planned', { req });
  const c2 = SLOTS.add('journey.planned', (v: unknown) => late.push(v)),
    late1 = late.length === 1 && (late[0] as { req: number }).req === 2 && early.length === 2;
  SLOTS.emit('journey.planned', { req: 3 });
  const c3 = SLOTS.add('journey.actions', () => (before.push(1), null));
  SLOTS.forget('journey.planned');
  const c4 = SLOTS.add('journey.planned', (v: unknown) => after.push(v));
  for (const fn of [c1, c2, c3, c4]) fn();
  const { startWhen, askedFor, LATEST, IDLE_WAIT } = await loadMod('start-time.ts', EXT_URL);
  const page = (asked = false, idle = true) => {
    let drawn!: () => void,
      begun = 0;
    const firstView = new Promise<void>((r) => {
        drawn = r;
      }),
      target = new EventTarget(),
      listeners = new Map<string, () => void>();
    const timers: { fn: () => void; ms: number }[] = [],
      idles: { fn: () => void; timeout: number }[] = [];
    startWhen(
      {
        asked,
        firstView,
        target: {
          addEventListener: (t: string, fn: () => void) => (listeners.set(t, fn), target.addEventListener(t, fn)),
          removeEventListener: (t: string, fn: () => void) => (listeners.delete(t), target.removeEventListener(t, fn)),
        },
        idle: idle ? (fn: () => void, o: { timeout: number }) => idles.push({ fn, timeout: o.timeout }) : undefined,
        setTimeout: (fn: () => void, ms: number) => timers.push({ fn, ms }),
      },
      () => begun++,
    );
    return { drawn, listeners, timers, idles, target, begun: () => begun };
  };
  const p1 = page(true),
    p2 = page(),
    p3 = page(),
    p4 = page(false, false),
    p5 = page();
  const initOk =
    p1.begun() === 1 &&
    !p1.listeners.size &&
    !p1.timers.length &&
    !p2.begun() &&
    ['pointerdown', 'keydown', 'wheel', 'click', 'focusin'].every((t) => p2.listeners.has(t));
  await tick();
  const waitOk = !p2.begun() && !p2.idles.length;
  await (p2.drawn(), tick());
  const idleOk = p2.idles.length === 1 && p2.idles[0].timeout === IDLE_WAIT && !p2.begun();
  p2.idles[0].fn();
  const idleRan = p2.begun() === 1 && !p2.listeners.size;
  p2.timers.forEach((t) => t.fn());
  p3.target.dispatchEvent(new Event('pointerdown'));
  const ptrOk = p2.begun() === 1 && p3.begun() === 1 && !p3.listeners.size;
  await (p3.drawn(), p4.drawn(), tick());
  p3.idles.forEach((i) => i.fn());
  p4.timers.find((t) => t.ms === 0)!.fn();
  p5.timers.find((t) => t.ms === LATEST)!.fn();
  assert(
    hl.linkOwner('#event/abc')?.id === 'l1' &&
      hl.linkOwner('#settings') === null &&
      !out.length &&
      heard === 4 &&
      late1 &&
      early.length === 3 &&
      late.length === 2 &&
      !before.length &&
      !after.length &&
      initOk &&
      waitOk &&
      idleOk &&
      idleRan &&
      ptrOk &&
      p3.begun() === 1 &&
      p4.begun() === 1 &&
      p5.begun() === 1 &&
      askedFor('#event/x', '', null) &&
      askedFor('', '?walk=zurich-hb', null) &&
      askedFor('', '', { layers: { pos: 1, layers: [{ k: 'plan' }] } }) &&
      !askedFor('', '', null) &&
      !askedFor('#', '?utm_source=x&fbclid=y', { layers: { pos: 0, layers: [] } }),
  );
});

group('Mountain biking (mtb)');
test('MTB speed model, smoothed heights, routing, lifts, one-way, options, mid-edge, hills, stepping stones, multi-piece lifts', () => {
  const [relaxed, steady, fast] = MTB.PRESETS.map((p): MtbPrefs => ({ ...p, max: 5 })),
    ss = MTB.segmentSeconds;
  const min = (m: number, dz: number, d: Difficulty, p: MtbPrefs) => ss(m, dz, d, p) / 60,
    rnd = mkRnd(),
    along = [0];
  for (const [m, dz, d, p, want] of [
    [5000, 400, 0, steady, 44.2],
    [5000, 400, 0, relaxed, 65],
    [5000, 400, 0, fast, 30],
    [3000, -360, 2, steady, 12.5],
    [3000, -360, 2, relaxed, 16.7],
    [3000, -360, 2, fast, 9.1],
    [1000, 150, 3, steady, 31.1],
    [10_000, -500, 0, steady, 22.5],
    [10_000, 0, 0, steady, 37.5],
  ] as [number, number, Difficulty, MtbPrefs, number][])
    assert(relNear(min(m, dz, d, p), want));
  while (along.at(-1)! < 1000) along.push(along.at(-1)! + 3 + 6 * rnd());
  const noisy: Trail = {
    k: 'path',
    c: along.map((a) => [8.3, 46 + a * dLat, Math.round(1000 + a / 10 + rnd() - 0.5)]),
  };
  const climbOf = (z: number[]) => z.reduce((a, x, i) => a + (i ? Math.max(0, x - z[i - 1]) : 0), 0),
    pz = MTB.profile(noisy);
  const grades = pz
    .slice(1)
    .map((x, i) => (x - pz[i]) / (along[i + 1] - along[i]))
    .slice(10, -10)
    .sort((a, b) => a - b);
  const ends = MTB.profile({
    k: 'track',
    c: [
      [8, 46, 1000],
      [8, 46.001, 1011],
      [8, 46.002, 1022],
    ],
  });
  const peak = MTB.profile({
    k: 'track',
    c: [
      [8, 46, 1000],
      [8, 46.001, 1013],
      [8, 46.002, 1001],
    ],
  })[1];
  const V: ExtLL = [8, 46],
    S: ExtLL = [8, 46.018],
    H: ExtLL = [8.004, 46.009],
    M: ExtLL = [8, 46.009],
    top: ExtLL = [8, 46.0178];
  const area = (o: { lift?: string; s?: number; u?: 1; flow2way?: boolean } = {}): MtbArea => ({
    n: 'Test',
    b: [7.99, 46, 8.04, 46.02],
    places: [{ n: 'Hut', k: 'restaurant', c: H }],
    lifts: o.lift === 'none' ? [] : [{ n: 'Lift', k: o.lift || 'chair_lift', c: [V, top], s: o.s, u: o.u }],
    trails: [
      {
        n: 'Road',
        k: 'track',
        c: [
          [8, 46, 1000],
          [8.03, 46, 1140],
          [8.03, 46.018, 1260],
          [8, 46.018, 1400],
        ],
      },
      {
        n: 'Flow',
        k: 'path',
        d: 2,
        o: o.flow2way ? undefined : 1,
        c: [
          [8, 46.018, 1400],
          [8.004, 46.009, 1200],
          [8, 46, 1000],
        ],
      },
      {
        n: 'Steep',
        k: 'path',
        d: 4,
        c: [
          [8, 46.018, 1400],
          [7.998, 46.009, 1200],
          [8, 46, 1000],
        ],
      },
    ],
  });
  const mr = (a: MtbArea, x: ExtLL, y: ExtLL, p: Partial<MtbPrefs> = {}) =>
    MTB.mtbRoute(a, x, y, { ...MTB.DEFAULT_PREFS, ...p });
  const r = mr(area(), V, H)!,
    cl = mr(area({ lift: 'none' }), V, S, { max: 5 })!,
    opts = MTB.mtbRouteOptions(area(), S, V, 16, 600);
  const T1: ExtLL = [8.01, 46.01],
    T2: ExtLL = [8.01 + 60 * lonM, 46.01],
    T3: ExtLL = [8.02, 46.01],
    T4: ExtLL = [8.03, 46.01];
  eq(
    MTB.bikeStations({
      ...area(),
      lifts: [
        { k: 'gondola', c: [V, T1] },
        { k: 'cable_car', c: [V, T2] },
        { k: 'funicular', c: [V, T3], u: 1 },
        { k: 'chair_lift', c: [V, T4] },
        { k: 'gondola', c: [T1, S], j: 1 },
      ],
    }),
    [T1, S],
  );
  const road = (o?: 1): MtbArea => ({
    ...area({ lift: 'none' }),
    trails: [
      {
        n: 'Long',
        k: 'track',
        o,
        c: [
          [8.1, 46, 1000],
          [8.1, 46.02, 1100],
        ],
      },
    ],
  });
  const mid: ExtLL = [8.1007, 46.01],
    north: ExtLL = [8.1, 46.0195],
    south: ExtLL = [8.1, 46.0005],
    onR = mr(road(), mid, north)!,
    nOn = MTB.nearestOn(road(), mid)!;
  const across: MtbArea = {
    ...road(),
    trails: [
      {
        n: 'Long',
        k: 'path',
        c: [
          [8.1, 46, 1000],
          [8.1, 46.02, 1000],
        ],
      },
      {
        n: 'Round',
        k: 'track',
        c: [
          [8.1 - 230 * lonM, 46.01, 1000],
          [8.1 - 230 * lonM, 46.025, 1000],
          [8.1 + 230 * lonM, 46.025, 1000],
          [8.1 + 230 * lonM, 46.01, 1000],
        ],
      },
    ],
  };
  const low: ExtLL = [8.2, 46.2],
    high: ExtLL = [8.2 + 520 * lonM, 46.2],
    F: ExtLL = [8, 46.1],
    G: ExtLL = [8, 46.1045];
  const hill: MtbArea = {
    n: 'Hill',
    b: [8.2, 46.2, 8.21, 46.21],
    lifts: [],
    places: [],
    trails: [
      {
        n: 'Switchback',
        k: 'track',
        c: [
          [...low, 1000],
          [8.2, 46.2 + 700 * dLat, 1075],
          [high[0], 46.2 + 700 * dLat, 1075],
          [...high, 1150],
        ],
      },
      {
        n: 'Stub',
        k: 'track',
        c: [
          [8.2 + 256 * lonM, 46.2, 1075],
          [8.2 + 264 * lonM, 46.2, 1075],
        ],
      },
    ],
  };
  const upH = mr(hill, low, high)!;
  const round = (w: number): [number, number, number][] => [
    [8, 46.1, 1000],
    [8 + w * lonM, 46.1, 1000],
    [8 + w * lonM, 46.1045, 1000],
    [8, 46.1045, 1000],
  ];
  const stones: MtbArea = {
    n: 'Stones',
    b: [8, 46.1, 8.02, 46.105],
    lifts: [],
    places: [],
    trails: [
      { n: 'Round', k: 'track', c: round(1350) },
      { n: 'Loop', k: 'path', d: 2, c: round(600) },
      {
        n: 'Spur',
        k: 'path',
        d: 3,
        c: [
          [8, 46.10225, 1000],
          [8.01, 46.10225, 1000],
        ],
      },
    ],
  };
  const dot: Trail = {
      n: 'Dot',
      k: 'track',
      c: [
        [8, 46.10225, 1000],
        [8, 46.10225, 1000],
      ],
    },
    at0 = { max: 0 as Difficulty };
  const pieces = (j?: 1): MtbArea => ({
    ...area(),
    lifts: [
      { n: 'G', k: 'gondola', c: [V, M] },
      { n: 'G', k: 'gondola', c: [M, top], j },
    ],
  });
  const ride1 = SC.distM(V, M) / 5.5,
    ride2 = SC.distM(M, top) / 5.5,
    sOf = (a: MtbArea, x: ExtLL, y: ExtLL) => mr(a, x, y, at0)?.s ?? NaN;
  const unnamed = (j?: 1): MtbArea => ({ ...area(), lifts: pieces(j).lifts.map((l) => ({ ...l, n: undefined })) });
  const llc = (a: MtbArea, x: ExtLL, y: ExtLL) => mr(a, x, y, at0)?.legs.filter((l) => l.kind === 'lift').length;
  for (const [a, x, y, p, want] of [
    [area(), V, S, {}, 'lift:Lift'],
    [area({ u: 1 }), V, S, {}, 'lift:Lift'],
    [area({ s: 3000 }), V, S, {}, 'trail:Road'],
    [area(), S, V, at0, 'trail:Road'],
    [area({ lift: 'gondola' }), S, V, at0, 'lift:Lift'],
    [area({ lift: 'gondola' }), S, V, { ...at0, noLiftDown: true }, 'trail:Road'],
    [area({ lift: 'gondola' }), V, S, { noLiftDown: true }, 'lift:Lift'],
    [area(), [9, 47], H, {}, 'none'],
    [area({ lift: 'none' }), V, H, {}, 'trail:Road trail:Flow'],
    [area({ lift: 'none', flow2way: true }), V, H, {}, 'trail:Flow'],
    [area(), S, V, { max: 1 }, 'trail:Road'],
    [area(), S, V, {}, 'trail:Flow'],
    [area(), S, V, { max: 5 }, 'trail:Flow'],
    [road(), [8.1007, 46.005], mid, {}, 'trail:Long'],
    [road(1), mid, south, {}, 'none'],
    [road(1), south, mid, {}, 'trail:Long'],
    [across, [8.1 - 230 * lonM, 46.01], [8.1 + 230 * lonM, 46.01], {}, 'trail:Round'],
    [hill, high, low, {}, 'trail:Switchback'],
    [stones, F, G, { max: 3 }, 'trail:Loop'],
    [{ ...stones, trails: [stones.trails[0], dot] }, F, G, {}, 'trail:Round'],
  ] as [MtbArea, ExtLL, ExtLL, Partial<MtbPrefs>, string][])
    eq(kindsOf(mr(a, x, y, p)), want);
  for (const [a, x, y, want] of [
    [pieces(1), V, top, 240 + ride1 + ride2],
    [pieces(1), M, top, 240 + ride2],
    [pieces(), M, top, 240 + ride2],
    [pieces(1), top, V, 240 + ride1 + ride2],
    [pieces(1), M, V, 240 + ride1],
    [pieces(), V, top, 480 + ride1 + ride2],
  ] as [MtbArea, ExtLL, ExtLL, number][])
    assert(relNear(sOf(a, x, y), want, 0.001));
  assert(
    min(1000, 40, 3, steady) < min(1000, 60, 3, steady) &&
      relNear(ss(1000, 60, 3, steady), Math.hypot(1000 / 0.9, 60 / 0.1), 0.001) &&
      relNear(ss(1000, 10, 4, steady), Math.hypot(1000 / 0.9, 10 / 0.1)) &&
      [relaxed, steady].every((p) => relNear(ss(1000, -100, 5, p), 1000 / 0.9, 0.001)) &&
      relNear(ss(1000, -100, 5, fast), 1000 / ((22 * 0.2) / 3.6), 0.001) &&
      !ss(0, 5, 0, steady) &&
      ss(1000, 900, 0, steady) === ss(1000, 400, 0, steady) &&
      climbOf(noisy.c.map((p) => p[2])) > 105 &&
      Math.abs(climbOf(pz) - 100) < 3 &&
      Math.abs(grades[grades.length >> 1] - 0.1) < 0.005 &&
      grades[0] > 0.08 &&
      grades.at(-1)! < 0.12 &&
      ends[0] === 1000 &&
      ends[2] === 1022 &&
      Math.abs(ends[1] - 1011) < 1e-9 &&
      peak < 1013 &&
      peak > 1010 &&
      kindsOf(r) === 'lift:Lift trail:Flow' &&
      r.legs.at(-1)!.c.at(-1)![1] === H[1] &&
      !r.up &&
      Math.round(r.down) === 200 &&
      r.s > 600 &&
      r.s < 1800 &&
      kindsOf(cl) === 'trail:Road' &&
      Math.round(cl.up) === 400 &&
      relNear(cl.s, 2825, 0.01) &&
      kindsOf(MTB.mtbRouteOptions(area({ lift: 'gondola' }), S, V, 16, 600, true).at(-1)!) === 'trail:Flow' &&
      mr(area({ lift: 'none' }), V, S, { ...relaxed, max: 2 })!.s >
        mr(area({ lift: 'none' }), V, S, { ...fast, max: 2 })!.s * 2 &&
      opts.map((o) => o.hardest).join() === '0,2' &&
      opts[1].s < opts[0].s - 60 &&
      MTB.mtbRouteOptions(area(), V, S, 16, 600).length === 1 &&
      kindsOf(onR) === 'trail:Long' &&
      relNear(onR.legs[0].m, 54, 0.05) &&
      Math.round(onR.up) === 48 &&
      relNear(nOn.m, 54, 0.05) &&
      Math.abs(nOn.ll[0] - 8.1) < 1e-9 &&
      Math.abs(nOn.ll[1] - 46.01) < 1e-6 &&
      MTB.nearestOn(road(), [8.11, 46.01]) === null &&
      kindsOf(upH) === 'trail:Switchback' &&
      relNear(upH.s, 1071, 0.02) &&
      MTB.mtbRouteOptions(stones, F, G, 16, 600)
        .map((o) => o.hardest)
        .join() === '0,2' &&
      mr({ ...stones, trails: [stones.trails[2]] }, F, G, { max: 3 })!.legs.some(
        (l) => l.kind === 'trail' && l.m > 0,
      ) &&
      llc(unnamed(1), V, top) === 1 &&
      llc(unnamed(1), top, V) === 1 &&
      llc(unnamed(), V, top) === 2 &&
      relNear(
        mr({ ...area(), lifts: [{ n: 'Lift', k: 'gondola', c: [V, top], s: -1000 }] }, V, S, at0)!.s,
        240 + SC.distM(V, top) / 5.5 + 22 / 0.9,
        0.02,
      ),
  );
});

test('MTB tracking, history storage/sanitization, measured prefs, area overlap & bikesOk', () => {
  const line = (lon: number, z0: number, z1: number, t: Partial<Trail> = {}): Trail => ({
    k: 'path',
    ...t,
    c: Array.from({ length: 51 }, (_, i) => [lon, 46.05 - i * 0.001, z0 + ((z1 - z0) * i) / 50]),
  });
  const ride: MtbArea = {
    n: 'Ride',
    b: [8.2, 46, 8.24, 46.05],
    places: [],
    lifts: [
      {
        n: 'Chair',
        k: 'chair_lift',
        c: [
          [8.23, 46.0],
          [8.23, 46.05],
        ],
      },
    ],
    trails: [
      line(8.2, 1500, 1000, { n: 'Down', d: 2 }),
      line(8.21, 1500, 1000, { n: 'Steep', d: 3 }),
      line(8.22, 1010, 1000, { n: 'Flat', d: 1, o: 1 }),
      line(8.2302, 1000, 1000, { n: 'Under', k: 'track' }),
      line(8.24, 1000, 1111, { n: 'Gentle', d: 4 }),
      line(8.25, 1000, 1000, { n: 'Level', k: 'track' }),
    ],
  };
  const rideOn = (fs: Fix[], a = ride) =>
    MTB.tally(runTrack<MtbArea, MtbHistory, Stretch>(MTB.trackFix, MTB.addStretch, fs, a));
  const mf = (y0: number, y1: number, ms: number, o?: FixOpt, x = 8.2) => mkFixes([x, y0], [x, y1], ms, o);
  const down = rideOn(mf(46.045, 46.005, 5)).down2,
    up = rideOn(mf(46.005, 46.045, 2));
  for (const [x, y0, y1, ms, o, want] of [
    [8.2, 46.005, 46.045, 6, {}, ''],
    [8.21, 46.005, 46.045, 2, {}, ''],
    [8.21, 46.045, 46.005, 4, {}, 'down3'],
    [8.22, 46.045, 46.005, 5, {}, 'flat1'],
    [8.22, 46.005, 46.045, 5, {}, ''],
    [8.23, 46.005, 46.045, 3, {}, ''],
    [8.2302, 46.005, 46.045, 5, {}, 'flat0'],
    [8.2, 46.045, 46.005, 5, { acc: 40 }, ''],
    [8.24, 46.045, 46.005, 2, {}, ''],
    [8.24, 46.005, 46.045, 4, {}, 'flat4'],
    [8.2, 46.045, 46.005, 5, { simulated: true }, ''],
  ] as [number, number, number, number, FixOpt, string][])
    eq(keys(rideOn(mf(y0, y1, ms, o, x))), want);
  const hair: MtbArea = {
    ...ride,
    lifts: [],
    trails: [
      {
        n: 'Hairpin',
        k: 'path',
        d: 2,
        c: [
          [8.1, 46.02, 1500],
          [8.1, 46.02 - 500 * dLat, 1450],
          [8.1 + 40 * lonM, 46.02 - 500 * dLat, 1446],
          [8.1 + 40 * lonM, 46.02, 1396],
        ],
      },
    ],
  };
  const hf = (e: number, s: number, t: number, acc = 5): Fix => ({
    ll: [8.1 + e * lonM, 46.02 - s * dLat],
    acc,
    t: 1e12 + t * 1000,
  });
  const hst: MtbTracker = { last: null },
    hfs: Fix[] = [],
    rnd = mkRnd();
  MTB.trackFix(hst, hair, hf(15, 400, 0));
  for (let a = 300, i = 0; a < 740; a += 1.39, i++)
    hfs.push(hf(a < 500 ? 0 : a < 540 ? a - 500 : 40, a < 500 ? a : a < 540 ? 500 : 1040 - a, i, 20));
  const wander = (fs: Fix[], sigma: number, acc: number) => {
    let ex = 0,
      ey = 0;
    return fs.map((f) => {
      [ex, ey] = [0.9 * ex + (rnd() * 2 - 1) * sigma * 0.75, 0.9 * ey + (rnd() * 2 - 1) * sigma * 0.75];
      return { ...f, acc, ll: [f.ll[0] + ex * lonM, f.ll[1] + ey * dLat] as ExtLL };
    });
  };
  const s20 = rideOn(wander(mf(46.005, 46.045, 1.39), 8, 20)).up2,
    bk = rideOn(wander(mf(46.005, 46.045, 5, {}, 8.25), 6, 15)).flat0;
  const idle = wander(
    Array.from({ length: 600 }, (_, i): Fix => ({ ll: [8.2, 46.02], acc: 15, t: 1e12 + i * 1000 })),
    8,
    15,
  );
  const full = mf(46.045, 46.035, 5),
    jumpy = full.map((f, i) => (i === 40 ? { ...f, ll: [8.25, 46.04] as ExtLL } : f));
  const jt = rideOn(jumpy).down2,
    ft = rideOn(full).down2,
    gt = rideOn(full.filter((_, i) => i < 30 || i > 60)).down2;
  const store = new Map<string, string>(),
    rec = (s: number, m: unknown, dz: number, top: number) => ({ s, m, dz, top });
  let isFull = false;
  const st = {
    get: (k: string) => store.get(k) ?? null,
    set: (k: string, v: string) => !isFull && !!store.set(k, v),
    remove: (k: string) => void store.delete(k),
  };
  const str: Stretch = { k: 'down', d: 2, s: 10, m: 50, dz: -5, top: 20 },
    tabA: Kept = { seen2: null, unsaved: [] },
    tabB: Kept = { seen2: null, unsaved: [] };
  for (const fn of [
    () => MTB.hold(st, tabA, '2026-12-11', str),
    () => MTB.writeHistory(st, tabA),
    () => MTB.readHistory(st, tabB),
    () => MTB.hold(st, tabB, '2026-12-12', str),
    () => MTB.deleteHistory(st),
    () => MTB.writeHistory(st, tabB),
  ])
    fn();
  const r50 = rec(10, 50, -5, 1),
    r1 = rec(1, 1, 0, 1),
    kD = (k: string, s: number, m: number, dz: number, top = 0) => ({ d: { [k]: { s, m, dz, top } } });
  const bad = MTB.migrateHistory({
    '2026-12-12': {
      down2: rec(10, 50, -5, 20),
      up3: rec(10, 50, 5, 9),
      up4: rec(10, 50, 5, 5),
      down6: r1,
      flat1: rec(0, 1, 0, 1),
      bogus: r1,
      down0: rec(10, 'x', 0, 1),
      down1: rec(10, 5, NaN, 1),
      flat0: rec(10, 5, 0, -1),
      up0: null,
    },
    garbage: { down2: r1 },
    '2026-12-11': { down2: { s: 10 } },
    '2026-12-10': [],
  });
  const dated = MTB.sanitize({
    '2026-99-99': { 'down2:-10': r50 },
    '2026-02-30': { 'down2:-10': r50 },
    '2026-02-28': { 'down2:-10': r50, 'down2:x': rec(1, 1, 0, 0) },
  });
  const days: MtbHistory = {},
    signs: MtbHistory = {},
    levelUp: MtbHistory = {};
  for (let i = 0; i < SC.MAX_DAYS + 5; i++)
    MTB.addStretch(days, nextDay('2026-01-01', i), { k: 'down', d: 1, s: 1, m: 5, dz: -1, top: 18 });
  const measure = (P: MtbPrefs, xs: [MtbKind, Difficulty, number, number][]) => {
    const h: MtbHistory = {};
    xs.forEach(([k, d, m, dz], i) =>
      MTB.addStretch(h, nextDay('2026-12-01', i % 3), { k, d, m, dz, s: MTB.segmentSeconds(m, dz, d, P), top: 30 }),
    );
    return h;
  };
  const mixed: [MtbKind, Difficulty, number, number][] = [
    ['down', 0, 5000, -400],
    ['down', 2, 3000, -300],
    ['down', 5, 1000, -200],
    ['flat', 1, 2000, -20],
    ['flat', 0, 2000, 40],
    ['up', 0, 4000, 320],
    ['up', 1, 2000, 200],
    ['up', 2, 1000, 100],
  ];
  for (const P of [
    { kmh: 20, climb: 750, max: 5 },
    { kmh: 32, climb: 600, max: 5 },
    { kmh: 9, climb: 300, max: 5 },
  ] as MtbPrefs[])
    eq(((h) => ((k) => [k, k && MTB.measuredClimb(h, k)])(MTB.measuredKmh(h)))(measure(P, mixed)), [P.kmh, P.climb]);
  for (const P of [
    { kmh: 24, climb: 900, max: 5 },
    { kmh: 12, climb: 450, max: 5 },
  ] as MtbPrefs[])
    eq(
      MTB.measuredKmh(
        measure(P, [
          ['flat', 0, 5000, 149],
          ['flat', 1, 2000, 50],
          ['flat', 2, 1000, 20],
        ]),
      ),
      P.kmh,
    );
  const v1 = {
      '2026-12-12': { down2: rec(700, 3000, -300, 20), 'flat0:0': rec(60, 300, 1.5, 20), flat4: rec(700, 1000, 20, 9) },
    },
    moved = MTB.migrateHistory(v1);
  MTB.addStretch(signs, '2026-12-12', { k: 'flat', d: 0, s: 60, m: 300, dz: -3, top: 18 });
  MTB.addStretch(signs, '2026-12-12', { k: 'flat', d: 0, s: 60.04, m: 300.04, dz: 5.004, top: 18.04 });
  for (let i = 0; i < 40; i++)
    MTB.addStretch(levelUp, '2026-12-12', { k: 'flat', d: 0, s: 30, m: 120, dz: 2.4, top: 16 });
  const big = { id: 'big', b: [7.99, 46, 8.03, 46.03] as [number, number, number, number] },
    small = { id: 'small', b: [8, 46, 8.01, 46.01] as [number, number, number, number] };
  const at = (loaded: [string, MtbArea][], ll: ExtLL = [8.005, 46.005]) =>
    MTB.areasAt([big, small], new Map(loaded), ll)
      .map((a) => a.id)
      .join();
  const bigD: MtbArea = {
    n: 'b',
    b: big.b,
    places: [],
    lifts: [],
    trails: [
      {
        k: 'path',
        c: [
          [8.005, 46.006, 0],
          [8.005, 46.004, 0],
        ],
      },
    ],
  };
  const smD: MtbArea = {
    n: 's',
    b: small.b,
    places: [],
    trails: [],
    lifts: [
      {
        k: 'gondola',
        c: [
          [8.009, 46.018],
          [8.0095, 46.019],
        ],
      },
    ],
  };
  const A = { id: 'A', b: [8, 46, 8.02, 46.02] as [number, number, number, number] },
    B = { id: 'B', b: [8.01, 46, 8.03, 46.02] as [number, number, number, number] };
  const pk = (near: (typeof A)[], lost: (typeof A)[], start: ExtLL | null, you: ExtLL | null) =>
    ((p) => p && `${p.area.id} ${p.from?.title ?? '-'} ${p.options.length}`)(
      SC.pickArea(near, lost, start && { title: 'top', ll: start }, you, 0, (a, f) =>
        a.id === 'A' && f[0] < 8.01 ? [`${a.id}`] : [],
      ),
    );
  const j = (...rides: Bikes[][]) => ({
    parts: [
      { type: 'walk' as const },
      ...rides.map((legs) => ({ type: 'ride' as const, legs: legs.map((bikes) => ({ bikes })) })),
    ],
  });
  assert(
    down &&
      relNear(down.m, 4448, 0.01) &&
      relNear(down.dz, -400, 0.01) &&
      relNear((down.m / down.s) * 3.6, 18, 0.01) &&
      keys(up) === 'up2' &&
      relNear(up.up2.dz, 400, 0.01) &&
      relNear((up.up2.dz / up.up2.s) * 3600, 648, 0.01) &&
      [0, null].every(
        (sp) =>
          !keys(
            rideOn(
              Array.from(
                { length: 600 },
                (_, i): Fix => ({ ll: [8.2, 46.02 + (i % 2 ? 2 : -2) * dLat], acc: 5, t: 1e12 + i * 1000, speed: sp }),
              ),
            ),
          ),
      ) &&
      !!MTB.trackFix(hst, hair, hf(15, 450, 5)) &&
      !MTB.trackFix(hst, hair, hf(28, 470, 10)) &&
      Object.values(rideOn(hfs, hair)).reduce((a, t) => a + t.m, 0) > 440 * 0.75 &&
      s20 &&
      s20.m > 4448 * 0.8 &&
      relNear((s20.m / s20.s) * 3.6, 5, 0.15) &&
      bk &&
      bk.m > 4448 * 0.9 &&
      relNear((bk.m / bk.s) * 3.6, 18, 0.1) &&
      Object.values(rideOn(idle)).reduce((a, t) => a + t.m, 0) < 30 &&
      relNear(rideOn(mf(46.005, 46.045, 1.4)).up2.m, 4448, 0.02) &&
      jt &&
      relNear(jt.m, ft.m, 0.01) &&
      jt.top < 25 &&
      gt &&
      Math.abs(ft.s - gt.s - 32) <= 2 &&
      Math.round(rideOn(mf(46.045, 46.005, 5, { speed: 5.5 })).down2.top) === 20 &&
      !store.has('history2') &&
      !keys(MTB.readHistory(st, { seen2: null, unsaved: [] })) &&
      ((isFull = true),
      MTB.hold(st, tabB, '2026-12-13', str),
      MTB.writeHistory(st, tabB),
      (isFull = false),
      MTB.writeHistory(st, tabB),
      keys(MTB.readHistory(st, tabA)) === '2026-12-13') &&
      keys(bad) === '2026-12-12' &&
      keys(bad['2026-12-12']) === 'down2:-10,up3:+10' &&
      [null, [], 'x', 5].every((x) => !keys(MTB.sanitize(x))) &&
      MTB.measuredKmh(bad) === null &&
      MTB.tally(bad).down2?.m === 50 &&
      keys(dated) === '2026-02-28' &&
      keys(dated['2026-02-28']) === 'down2:-10' &&
      keys(days).split(',').length === SC.MAX_DAYS &&
      !days['2026-01-01'] &&
      MTB.tally(days).down1?.s === SC.MAX_DAYS &&
      MTB.measuredKmh(days) === null &&
      MTB.measuredKmh(
        measure({ ...MTB.DEFAULT_PREFS, max: 5 }, [
          ['down', 2, 1000, -40],
          ['down', 2, 1000, -300],
          ['down', 2, 1000, -40],
          ['down', 2, 1000, -300],
        ]),
      ) === 16 &&
      keys(moved['2026-12-12']) === 'down2:-10,flat0:+0,flat4:+2' &&
      MTB.measuredKmh(moved) !== null &&
      MTB.measuredClimb(moved, 16) === null &&
      !keys(MTB.sanitize(v1)) &&
      !keys(MTB.sanitize(kD('up0:6', 1, 5, 0.3, 9))) &&
      keys(signs['2026-12-12']) === 'flat0:-2,flat0:+2' &&
      JSON.stringify(signs['2026-12-12']['flat0:+2']) === '{"s":60,"m":300,"dz":5,"top":18}' &&
      MTB.measuredClimb(levelUp, 16) === null &&
      MTB.measuredKmh(levelUp) !== null &&
      MTB.measuredClimb(kD('up0', 599, 2000, 150, 10), 16) === null &&
      at([
        ['big', bigD],
        ['small', smD],
      ]) === 'big,small' &&
      at([]) === 'small,big' &&
      at([], [9, 47]) === '' &&
      at([
        [
          'big',
          {
            ...bigD,
            trails: [
              {
                k: 'track',
                c: [
                  [8.005, 45.99, 0],
                  [8.005, 46.02, 0],
                ],
              },
            ],
          },
        ],
        [
          'small',
          {
            ...smD,
            lifts: [
              {
                k: 'gondola',
                c: [
                  [8.005, 46.0068],
                  [8.006, 46.008],
                ],
              },
            ],
          },
        ],
      ]) === 'big,small' &&
      SC.bikesOk(j()) &&
      !SC.bikeReservation(j()) &&
      SC.bikesOk(j([Bikes.UNSPECIFIED], [Bikes.ALLOWED])) &&
      !SC.bikeReservation(j([Bikes.UNSPECIFIED], [Bikes.ALLOWED])) &&
      SC.bikesOk(j([Bikes.ALLOWED], [Bikes.RESERVATION])) &&
      SC.bikeReservation(j([Bikes.ALLOWED], [Bikes.RESERVATION])) &&
      !SC.bikesOk(j([Bikes.ALLOWED], [Bikes.ALLOWED, Bikes.NONE])) &&
      !SC.bikesOk(j([Bikes.NONE, Bikes.RESERVATION])),
  );
  eq(
    [
      MTB.measuredKmh(kD('down0', 600, 30000, -2000)),
      MTB.measuredKmh(kD('down0', 600, 300, -20)),
      MTB.measuredClimb(kD('up0', 600, 100, 10), 16),
      MTB.measuredClimb(kD('up0', 600, 10000, 1000), 16),
      pk([A], [B], null, [8.002, 46.01]),
      pk([A], [B], null, [8.028, 46.01]),
      pk([], [A, B], null, [8.002, 46.01]),
      pk([A, B], [], [8.002, 46.01], [8.028, 46.01]),
      pk([B], [], [8.002, 46.01], [8.028, 46.01]),
      pk([B], [A], [8.002, 46.01], [8.028, 46.01]),
      pk([A, B], [], [9, 47], [8.002, 46.01]),
    ],
    [40, 6, 100, 2000, 'A your position 1', null, null, 'A top 1', 'B top 0', null, 'A top 0'],
  );
});

if (fs.existsSync('data/mtb/areas.json')) {
  test('real mtb/ areas: routing, walk bounds, options, place boxes, lift-trail joins', () => {
    const len = (c: ExtLL[]) => c.reduce((s, p, i) => (i ? s + SC.distM(c[i - 1], p) : 0), 0);
    const { all, boxes } = checkRealAreas<MtbArea>(
      'data/mtb',
      len,
      (d, a, b) => MTB.mtbRoute(d, a, b, MTB.DEFAULT_PREFS),
      (d, a, b) => MTB.mtbRouteOptions(d, a, b, MTB.DEFAULT_PREFS.kmh, MTB.DEFAULT_PREFS.climb),
      2 * SC.REACH_M + SC.JOIN_M + 1,
    );
    const seg = (p: ExtLL, a: number[], b: number[]) => {
      const kx = Math.cos((p[1] * Math.PI) / 180) * 111_195,
        ax = (a[0] - p[0]) * kx,
        ay = (a[1] - p[1]) * 111_195;
      const dx = (b[0] - a[0]) * kx,
        dy = (b[1] - a[1]) * 111_195,
        t = Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (dx * dx + dy * dy || 1e-18)));
      return Math.hypot(ax + t * dx, ay + t * dy);
    };
    const astray = [...all].flatMap(([id, d]) =>
      d.places.filter((p) => !MTB.areasAt(boxes, all, p.c, SC.REACH_M / 111_195).some((a) => a.id === id)),
    );
    const apart = [...all].flatMap(([, d]) =>
      d.lifts.flatMap((l) =>
        [l.c[0], l.c.at(-1)!].flatMap((e) =>
          d.trails.filter(
            (t) =>
              t.c.some((q, i) => i && seg(e, t.c[i - 1], q) < SC.JOIN_M - 1) &&
              !t.c.some((q) => SC.distM(q, e) <= SC.JOIN_M),
          ),
        ),
      ),
    );
    assert(
      !astray.length &&
        ![...all].flatMap(([, d]) => d.places.filter((p) => !MTB.nearestOn(d, p.c))).length &&
        !apart.length,
    );
  });
}

group('Ski (ski)');
test('Ski router, waits, tracking, Ski down/there, piste maps, overlap & pickArea', () => {
  const V: ExtLL = [8, 46],
    S: ExtLL = [8, 46.018],
    H: ExtLL = [8.012, 46.009],
    M: ExtLL = [8, 46.009],
    top: ExtLL = [8, 46.0178];
  const east = (t: number): ExtLL => [8.012, 46.018 - t * 0.018],
    west = (t: number): ExtLL => [7.999, 46.018 - t * 0.018];
  const area = (liftKind = 'chair_lift'): SkiArea => ({
    n: 'Test',
    b: [7.99, 46, 8.01, 46.02],
    places: [{ n: 'Hut', k: 'restaurant', c: H }],
    lifts: [{ n: 'Lift', k: liftKind, c: [V, M, top] }],
    pistes: [
      { n: 'Red', d: 'intermediate', c: [[8.0003, 46.018], ...[0, 0.25, 0.5, 0.75].map(east), [8.0003, 46.0001]] },
      { n: 'Black', d: 'advanced', c: [[7.9997, 46.018], ...[0, 0.5].map(west), [7.9997, 46.0001]] },
    ],
  });
  const sr = (a: SkiArea, x: ExtLL, y: ExtLL, p: Partial<typeof SKI.DEFAULT_PREFS> = {}) =>
    SKI.skiRoute(a, x, y, { ...SKI.DEFAULT_PREFS, ...p });
  const r = sr(area(), V, H)!,
    opts = SKI.skiRouteOptions(area(), S, V, 25),
    up = sr(area(), V, S)!,
    nov = { max: 'novice' as const };
  const halves = (j?: 1): SkiArea => ({
    ...area(),
    lifts: [
      { n: 'Lift', k: 'chair_lift', c: [V, M] },
      { n: 'Lift', k: 'chair_lift', c: [M, top], j },
    ],
  });
  const gond = (j?: 1): SkiArea => ({ ...halves(j), lifts: halves(j).lifts.map((l) => ({ ...l, k: 'gondola' })) });
  for (const [a, x, y, p, want] of [
    [area(), S, V, {}, 'piste:Black'],
    [area(), S, V, { max: 'intermediate' }, 'piste:Red'],
    [area(), S, V, { max: 'easy' }, 'none'],
    [area(), S, [8, 46.0005], { max: 'easy' }, 'none'],
    [area('gondola'), S, V, { max: 'easy' }, 'lift:Lift'],
    [area('gondola'), S, V, { max: 'easy', skisDown: true }, 'none'],
    [area(), [9, 47], H, {}, 'none'],
  ] as [SkiArea, ExtLL, ExtLL, Partial<typeof SKI.DEFAULT_PREFS>, string][])
    eq(kindsOf(sr(a, x, y, p)), want);
  const ski = (fs: Fix[], a = area()) =>
    runTrack<SkiArea, SkiHistory, NonNullable<ReturnType<typeof SC.trackFix>>>(SC.trackFix, SC.addStretch, fs, a);
  const sDay = (fs: Fix[], a = area()) => ski(fs, a)['2026-12-12'] || {},
    er = (o?: FixOpt) => mkFixes(east(0.05), east(0.65), 10, o),
    eRun = er();
  const red = sDay(er({ side: 12 })),
    rt = red.intermediate,
    under = area('gondola'),
    tw = area();
  under.pistes.push({
    n: 'Under',
    d: 'easy',
    c: [
      [8.0002, 46.0178],
      [8.0002, 46.001],
    ],
  });
  tw.pistes[0].w = 1;
  const jumpy = eRun.map((f, i) => (i === 40 ? { ...f, ll: [8.02, 46.01] as ExtLL } : f));
  const twoOff = eRun.map((f, i) =>
    i === 40 ? { ...f, ll: [8.02, 46.01] as ExtLL } : i === 41 ? { ...f, ll: [8.02, 46.0101] as ExtLL } : f,
  );
  const jt = sDay(jumpy).intermediate,
    gt = sDay(eRun.filter((_, i) => i < 30 || i > 60)).intermediate,
    tt = sDay(twoOff).intermediate!;
  const run2: SkiArea = {
    ...area(),
    pistes: [
      {
        n: 'Upper',
        d: 'intermediate',
        c: [
          [8.05, 46.02],
          [8.05, 46.01],
        ],
      },
      {
        n: 'Lower',
        d: 'easy',
        c: [
          [8.05, 46.01],
          [8.05, 46],
        ],
      },
    ],
  };
  const both = sDay(mkFixes([8.05, 46.019], [8.05, 46.001], 10), run2),
    ns = sDay(er({ jitter: 4 })).intermediate!;
  const hair: SkiArea = {
    ...area(),
    pistes: [
      {
        n: 'H',
        d: 'advanced',
        c: [
          [8.1, 46.02],
          [8.1, 46.02 - 500 * dLat],
          [8.1 + 40 * lonM, 46.02 - 500 * dLat],
          [8.1 + 40 * lonM, 46.02],
        ],
      },
    ],
  };
  const hst: SkiTracker = { last: null },
    hf = (e: number, s: number, t: number): Fix => ({
      ll: [8.1 + e * lonM, 46.02 - s * dLat],
      acc: 5,
      t: 1e12 + t * 1000,
    });
  SC.trackFix(hst, hair, hf(15, 400, 0));
  const straight: SkiArea = {
    n: 'S',
    b: [8.2, 46, 8.2, 46.05],
    lifts: [],
    places: [],
    pistes: [
      {
        n: 'L',
        d: 'easy',
        c: [
          [8.2, 46.05],
          [8.2, 46.0],
        ],
      },
    ],
  };
  const noisyRun = (ms: number, sigma: number, hz: number, stop = 0) => {
    const rnd = mkRnd();
    let e = 0,
      at = 0;
    const t = sDay(
      Array.from({ length: 400 * hz }, (_, i): Fix => {
        e = 0.7 * e + Math.sqrt(-2 * Math.log(rnd())) * Math.cos(2 * Math.PI * rnd()) * sigma * Math.sqrt(1 - 0.49);
        if (i && (i / hz) % 40 < 40 - stop) at += ms / hz;
        return { ll: [8.2, 46.05 - (at + e) * dLat], acc: 5, t: 1e12 + (i / hz) * 1000 };
      }),
      straight,
    ).easy;
    return { kmh: t ? (t.m / t.s) * 3.6 : 0, s: t?.s ?? 0 };
  };
  const along = (pts: [number, number][]) =>
    sDay(
      pts.map(([t, m]): Fix => ({ ll: [8.2, 46.05 - m * dLat], acc: 5, t: 1e12 + t * 1000 })),
      straight,
    ).easy;
  const sc = (s: number, m: unknown, top: number) => ({ s, m, top }),
    days: SkiHistory = {};
  const bad = SC.sanitize({
    '2026-12-12': {
      easy: null,
      bogus: sc(1, 1, 1),
      intermediate: sc(0, 1, 1),
      advanced: sc(10, 'x', 1),
      expert: sc(10, 5, -1),
      freeride: sc(Infinity, 5, 1),
      novice: sc(10, 50, 20),
    },
    garbage: { easy: sc(1, 1, 1) },
    '2026-12-11': { easy: { s: 10 } },
    '2026-12-10': [],
  });
  for (let i = 0; i < SC.MAX_DAYS + 5; i++)
    SC.addStretch(days, nextDay('2026-01-01', i), { d: 'easy', s: 1, m: 5, top: 18 });
  type Trip = Parameters<typeof SC.valleyStop>[0]['best'];
  const rPart = (category: string, to: string) => ({
    type: 'ride',
    line: { category },
    to: { quay: { stationName: to } },
  });
  const trip = (...parts: object[]) => ({ parts }) as Trip,
    wlk = { type: 'walk' },
    hm = (t: number) => `${swissParts(t).date} ${swissParts(t).time}`;
  const valley = (best: Trip, ...list: Trip[]) =>
      SC.valleyStop({ best, list: [best, ...list] })?.quay?.stationName ?? null,
    d13 = (s: string) => fromSwiss('2026-12-13', s);
  const starts: ExtLL[] = [S, V, H, M, [9, 47]],
    one = starts.map((f) => sr(area('gondola'), f, H)?.s ?? Infinity);
  const tops: SkiArea = {
      ...area('gondola'),
      lifts: [
        ...area('gondola').lifts,
        {
          k: 'cable_car',
          c: [
            [7.9996, 46],
            [7.9996, 46.0179],
          ],
        },
        { k: 'chair_lift', c: [[8.012, 46], east(0.02)] },
        { k: 'gondola', c: [V, M] },
      ],
    },
    sts = SKI.skiStations(tops, H, SKI.DEFAULT_PREFS);
  const affine = (ll: ExtLL): [number, number] => [
    1000 + (ll[0] - 8) * 20_000 - (ll[1] - 46) * 3000,
    800 - (ll[1] - 46) * 25_000 + (ll[0] - 8) * 2000,
  ];
  const corners: ExtLL[] = [
    [7.98, 45.99],
    [8.02, 45.99],
    [7.98, 46.02],
    [8.02, 46.02],
    [8, 46.005],
  ];
  const flat: PisteMap = {
    url: '',
    w: 2000,
    h: 1200,
    p: corners.map((c) => [...c, ...affine(c)] as [number, number, number, number]),
  };
  const pNear = (a: [number, number], b: [number, number], px: number) => Math.hypot(a[0] - b[0], a[1] - b[1]) <= px;
  const bent: PisteMap = { ...flat, p: flat.p.map((q, i) => (i === 4 ? [q[0], q[1], q[2] + 40, q[3]] : q)) },
    half = SKI.mapPixel(bent, [8.01, 46.005]);
  const col: PisteMap = {
    ...flat,
    p: [0, 1, 2, 3, 4].map((i) => [8 + i * 0.005, 46 + i * 0.003, 100 + i * 200, 100 + i * 150]),
  };
  const mvMap: PisteMap = {
    ...flat,
    p: flat.p.map(([lon, ...q]) => [lon + 0.01, ...q] as [number, number, number, number]),
  };
  const pickM = (ids: string[], ll: ExtLL) =>
    ((x) => x && x.id + (x.m === mvMap ? ':moved' : ''))(
      SKI.pickMap({ x: flat, z: [{ url: 'l' }, mvMap], w: [flat, mvMap], l: { url: 'l' } }, ids, ll),
    );
  const big = { id: 'big', b: [7.99, 46, 8.03, 46.03] as [number, number, number, number] },
    small = { id: 'small', b: [8, 46, 8.01, 46.01] as [number, number, number, number] };
  const at = (loaded: [string, SkiArea][], ll: ExtLL = [8.005, 46.005], m = 0) =>
    SKI.areasAt([big, small], new Map(loaded), ll, m)
      .map((a) => a.id)
      .join();
  const bigD: SkiArea = {
    ...area(),
    b: big.b,
    pistes: [
      {
        d: 'easy',
        c: [
          [8.005, 46.006],
          [8.005, 46.004],
        ],
      },
    ],
    lifts: [],
  };
  const smD: SkiArea = {
    ...area(),
    b: small.b,
    pistes: [],
    lifts: [
      {
        k: 'drag_lift',
        c: [
          [8.009, 46.018],
          [8.0095, 46.019],
        ],
      },
    ],
  };
  const A = { id: 'A', n: 'A', b: area().b, d: area() },
    inB: ExtLL = [8.025, 46.012],
    m = SC.REACH_M / 111_195;
  const B = {
    id: 'B',
    n: 'B',
    b: [8.005, 46, 8.03, 46.02] as [number, number, number, number],
    d: {
      ...area(),
      b: [8.005, 46, 8.03, 46.02],
      places: [],
      pistes: [],
      lifts: [
        {
          k: 'drag_lift',
          c: [
            [8.025, 46.005],
            [8.026, 46.01],
          ],
        },
      ],
    } as SkiArea,
  };
  const pickA = (near: (typeof A)[], lost: (typeof A)[], start: ExtLL | null, you: ExtLL | null) =>
    ((p) => p && `${p.area.id} ${p.from?.title ?? '-'} ${p.options.length ? 'way' : 'none'}`)(
      SC.pickArea(near, lost, start && { title: 'top', ll: start }, you, m, (a, f) =>
        SKI.skiRouteOptions(a.d, f, H, 25),
      ),
    );
  const there = (named: (typeof A)[], got: unknown[], atL: (typeof A)[], tapped: typeof A) =>
    ((t) => `${t.near.map((a) => a.id)}/${t.lost.map((a) => a.id)}`)(
      SC.loadedThere(named, (a) => !!got[named.indexOf(a)], atL, tapped),
    );
  const cache = new Set([B]),
    retried = () =>
      ((t) => `${t.near.map((a) => a.id)}/${t.lost.map((a) => a.id)} ${pickA(t.near, t.lost, S, inB)}`)(
        SC.loadedThere([A, B], (a) => cache.has(a), [B, A], A),
      );
  const plan = (got: unknown[], start: ExtLL | null, you: ExtLL | null) =>
    ((t) => pickA(t.near, t.lost, start, you))(SC.loadedThere([B, A], (a) => !!got[[B, A].indexOf(a)], [B, A], B));
  const on = (l: (typeof A)[], st: ExtLL | null, tr: ExtLL | null, y: ExtLL | null) =>
    ((o) => (o.outside ? 'outside' : o.on ? 'on' : '-'))(SC.startOn(l, st, tr, y, m));
  const r0 = retried();
  cache.add(A);
  const lift = (category: string, ...stops: string[]) => ({
    type: 'ride',
    line: { category },
    stops: stops.map((s) => ({ quay: { stationId: s } })),
  });
  const viaIn = (via: { kanteId?: string } | null, ...parts: object[]) =>
    SC.viaOnLifts({ best: trip(...parts) as never, list: [] }, via);
  const lifts = [
    lift('PB', 'st:top', 'st:mid'),
    wlk,
    lift('GB', 'st:mid2', 'st:valley'),
    lift('IR', 'st:valley', 'st:town', 'st:city'),
  ];
  const pin = { title: 'Dropped pin', lngLat: [8.0001, 46.0178] as ExtLL, stayS: 900 },
    platLL: ExtLL = [8, 46.0178 - 100 / 111_195];
  const sk1 = (k: string, s: number, m: number, top = 0) => SC.measuredKmh({ d: { [k]: { s, m, top } } });
  assert(
    kindsOf(r) === 'lift:Lift piste:Red' &&
      r.legs.at(-1)!.c.at(-1)![1] === H[1] &&
      r.s > 120 &&
      r.s < 1800 &&
      opts.map((o) => o.hardest).join() === 'intermediate,advanced' &&
      opts[1].s < opts[0].s &&
      SKI.skiRouteOptions(area(), V, S, 25).length === 1 &&
      kindsOf(up) === 'lift:Lift' &&
      kindsOf(SKI.skiRouteOptions(area('gondola'), S, V, 25, undefined, true)[0]) === 'piste:Red' &&
      sr(area(), S, V, { kmh: 12 })!.s > sr(area(), S, V, { kmh: 40 })!.s * 2 &&
      sr(area(), V, S, { waits: [600] })!.s - up.s === 480 &&
      sr(area(), V, S, { waits: [Infinity] }) === null &&
      Math.abs(sr(halves(1), V, S)!.s - up.s) < 1 &&
      Math.round(sr(halves(), V, S)!.s - up.s) === 120 &&
      !!sr(halves(1), M, S) &&
      Math.abs(sr(gond(1), top, M, nov)!.s - sr(gond(), top, M, nov)!.s) < 1 &&
      Math.abs(sr(gond(1), top, V, nov)!.s - sr(area('gondola'), top, V, nov)!.s) < 1 &&
      rt &&
      keys(red) === 'intermediate' &&
      Math.abs(rt.m - 1200) < 15 &&
      Math.abs(rt.s - 120) < 2 &&
      Math.abs((rt.m / rt.s) * 3.6 - 36) < 1 &&
      rt.top < 60 &&
      Math.round(sDay(er({ side: 12, speed: 11 })).intermediate!.top) === 40 &&
      !keys(ski(mkFixes(V, [8, 46.0175], 5))) &&
      !keys(ski(mkFixes(west(1), west(0), 5))) &&
      !keys(ski(mkFixes([8, 46.0175], [8, 46.001], 7), under)) &&
      !!sDay(mkFixes([8.0004, 46.0175], [8.0004, 46.001], 7), under).easy &&
      !keys(ski(er({ acc: 40 }))) &&
      !keys(ski(mkFixes(east(0.3), east(0.3), 1).concat(mkFixes(east(0.3), east(0.31), 0.5)))) &&
      jt &&
      Math.abs(jt.m - 1200) < 15 &&
      jt.top < 40 &&
      gt &&
      gt.s === 88 &&
      !keys(ski(er({ simulated: true }))) &&
      !sDay(eRun, tw).intermediate &&
      sDay(eRun.flatMap((f) => [f, { ...f }])).intermediate?.s === 120 &&
      both.intermediate &&
      both.easy &&
      Math.abs(both.intermediate.m + both.easy.m - 2000) < 15 &&
      !!SC.trackFix(hst, hair, hf(15, 450, 5)) &&
      !SC.trackFix(hst, hair, hf(28, 470, 10)) &&
      [0, 60, 25].every((sp) => Math.round(sDay(er({ speed: sp })).intermediate!.top) === 36) &&
      Math.abs((ns.m / ns.s) * 3.6 - 36) < 1 &&
      ns.top < 45 &&
      tt.m < 1215 &&
      tt.m > 1100 &&
      tt.top < 40 &&
      Math.abs(sDay([{ ll: [8.02, 46.01], acc: 5, t: 1e12 - 1000 }, ...eRun]).intermediate!.m - 1200) < 25 &&
      (
        [
          [3, 3, 1, 10.3, 11.3],
          [2, 4, 1, 7.2, 10.5],
          [10, 2, 5, 35.5, 36.5],
          [2, 2, 5, 7, 8],
          [25, 3, 5, 88.5, 91.5],
        ] as const
      ).every(([ms, sig, hz, lo, hi]) => ((nr) => nr.kmh >= lo && nr.kmh <= hi)(noisyRun(ms, sig, hz))) &&
      (
        [
          [1, 1],
          [2, 5],
        ] as const
      ).every(([sig, hz]) => ((nr) => nr.kmh > 23 && nr.kmh < 30 && nr.s < 305)(noisyRun(8, sig, hz, 15))) &&
      (
        [
          [3, 1],
          [2, 5],
        ] as const
      ).every(([sig, hz]) => noisyRun(0, sig, hz).s < 100) &&
      !along([
        [0, 100],
        [1, 100],
        [2, 100],
        [3, 100],
        [4, 100],
        [5, 250],
        [6, 100],
        [7, 100],
      ]) &&
      along([
        [0, 100],
        [1, 100],
        [2, 100],
        [3, 100],
        [4, 100],
        [21, 270],
      ])?.m.toFixed() === '170' &&
      !along([
        [0, 100],
        [0.2, 85],
        [0.4, 85],
        [0.6, 100],
        [0.9, 100],
      ]) &&
      [null, [], 'x', 5].every((x) => !keys(SC.sanitize(x))) &&
      SC.measuredKmh(bad) === null &&
      SC.tally(bad).novice?.m === 50 &&
      Object.keys(days).length === SC.MAX_DAYS &&
      !days['2026-01-01'] &&
      SC.tally(days).easy?.s === SC.MAX_DAYS &&
      SC.measuredKmh(days) === null &&
      SKI.skiTimes(area('gondola'), starts, H, SKI.DEFAULT_PREFS).every(
        (s, i) => s === one[i] || Math.abs(s - one[i]) < 1e-6,
      ) &&
      sts.map((x) => x.ll.join()).join(' ') === '8,46.0178 8,46.009' &&
      Math.abs(sts[0].s - sr(tops, sts[0].ll, H)!.s) < 1e-6 &&
      pNear(SKI.mapPixel(flat, [8.011, 46.013]), affine([8.011, 46.013]), 1e-6) &&
      bent.p.every((q) => pNear(SKI.mapPixel(bent, [q[0], q[1]]), [q[2], q[3]], 1e-6)) &&
      pNear(half, affine([8.01, 46.005]), 40) &&
      half[0] > affine([8.01, 46.005])[0] &&
      SKI.onMap(bent, [8, 46.005]) !== null &&
      SKI.onMap(bent, [8.2, 46.005]) === null &&
      SKI.onMap(bent, [8, 46.02]) === null &&
      SKI.mapPixel(col, [8.01, 46.01]).every(Number.isNaN) &&
      SKI.onMap(col, [8.01, 46.006]) === null &&
      viaIn({ kanteId: 'st:mid' }, ...lifts) &&
      viaIn({ kanteId: 'st:mid2' }, ...lifts) &&
      !viaIn({ kanteId: 'st:valley' }, ...lifts) &&
      !viaIn({ kanteId: 'st:town' }, ...lifts) &&
      !viaIn(null, ...lifts) &&
      viaIn(
        {},
        lift('PB', 'st:top', 'st:mid'),
        { type: 'walk', kind: 5 },
        { type: 'walk' },
        lift('GB', 'st:mid2', 'st:valley'),
      ) &&
      !viaIn({}, ...lifts.slice(0, 3), { type: 'walk', kind: 5 }) &&
      JSON.stringify(SC.viaToTop(pin, top)) === '{"via":null,"stayS":900}' &&
      SC.viaToTop({ ...pin, lngLat: [8.01, 46.0178] }, top).via?.stayS === 900 &&
      SC.viaToTop({ ...pin, lngLat: [8.01, 46.0178] }, top).stayS === 0 &&
      SC.viaToTop(null, top).via === null &&
      SC.viaPastStop(pin, true, platLL) &&
      !SC.viaPastStop(pin, true, [8.0001, 46.01785]) &&
      !SC.viaPastStop(pin, false, platLL) &&
      !SC.viaPastStop(null, true, platLL),
  );
  eq(
    [
      bad,
      sk1('intermediate', 600, 6000, 50),
      SC.measuredKmh({ a: { easy: { s: 300, m: 3000, top: 40 } }, b: { advanced: { s: 300, m: 2250, top: 30 } } }),
      sk1('easy', 600, 24000),
      sk1('easy', 600, 300),
      valley(
        trip(wlk, rPart('PB', 'Mid'), wlk, rPart('GB', 'Valley'), wlk, rPart('B', 'Village'), rPart('GB', 'Other')),
      ),
      valley(trip(rPart('B', 'Village')), trip(rPart('FUN', 'Foot'), rPart('IR', 'City'))),
      valley(trip(wlk), trip(rPart('B', 'Village'), rPart('GB', 'Up'))),
      hm(SC.downAt({ date: '', time: '' }, d13('11:00') + 20_000, 840)),
      hm(SC.downAt({ date: '', time: '' }, d13('23:50'), 900)),
      hm(SC.downAt({ date: '2026-12-14', time: '09:00' }, d13('23:50'), 600)),
      hm(SC.downAt({ date: '', time: '08:00' }, d13('11:00'), 600)),
      pickM(['x', 'z'], [8.012, 46.005]),
      pickM(['w'], [8.012, 46.005]),
      pickM(['w'], [8.02, 46.019]),
      pickM(['x', 'l'], [7.95, 46.005]),
      pickM(['x'], [9, 47]),
      pickM(['z', 'x'], [9, 47]),
      pickM(['l', 'x'], [9, 47]),
      pickM(['l', 'x'], [8, 46.005]),
      pickM(['y'], [8, 46.005]),
      pickM(['y', 'l'], [9, 47]),
      pickM(['y', 'x'], [8, 46.005]),
      at([
        ['big', bigD],
        ['small', smD],
      ]),
      at([]),
      at([['small', smD]]),
      at([], [8.0105, 46.005], 0.001),
      at([], [9, 47]),
      at([], [8.0312, 46.005], 0.001),
      pickA([B, A], [], S, inB),
      pickA([B, A], [], inB, V),
      pickA([A], [B], inB, V),
      pickA([A], [B], null, V),
      there([A, B], [1, 1], [B], A),
      there([A, B], [1, 1], [B, A], A),
      there([A, B], [1, null], [B, A], A),
      there([A, B], [null, 1], [B], A),
      r0,
      retried(),
      plan([null, 1], null, V),
      plan([null, 1], inB, V),
      plan([1, 1], S, inB),
      SC.triedIn([B, A], { title: 't', ll: S }, inB, m)
        .map((a) => a.id)
        .join(),
      SC.triedIn([A, B], null, inB, m)
        .map((a) => a.id)
        .join(),
      on([B], S, inB, inB),
      on([A], S, [9, 47], null),
      on([A], null, [9, 47], V),
      on([A], null, null, V),
      on([A], null, V, null),
    ],
    [
      { '2026-12-12': { novice: { s: 10, m: 50, top: 20 } } },
      40,
      36,
      80,
      5,
      'Valley',
      'Foot',
      null,
      '2026-12-13 11:15',
      '2026-12-14 00:05',
      '2026-12-14 09:10',
      '2026-12-13 11:10',
      'x',
      'w:moved',
      'w',
      'x',
      'x',
      'z',
      'l',
      'x',
      null,
      null,
      null,
      'big,small',
      'small,big',
      'small,big',
      'big,small',
      '',
      'big',
      'A top way',
      'B top none',
      null,
      'A your position way',
      'A,B/',
      'A,B/',
      'A/B',
      'B/A',
      'B/A null',
      'A,B/ A top way',
      'A your position way',
      null,
      'A top way',
      'A',
      'B,A',
      'outside',
      'on',
      'outside',
      'on',
      '-',
    ],
  );
});

test('Ski day: which valley station, and which journey there', () => {
  const real = (id: string) => JSON.parse(fs.readFileSync(`data/ski/${id}.json`, 'utf8')) as SkiArea,
    names = (id: string, max?: number) => DAY.valleys(real(id), () => null, max).map((v) => v.name);
  const adel = names('adelboden-lenk', 99),
    foot = (id: string, re: RegExp) => real(id).lifts.find((l) => re.test(l.n || ''))!.c[0];
  assert(
    adel[0] === 'Oey-Bergläger' &&
      !adel.some((n) => /Tschenten/.test(n)) &&
      names('adelboden-lenk').length <= DAY.MAX_PLANS,
    `Adelboden: ${adel}`,
  );
  // (a village's walk between two lifts, and a side that reaches 39% of the area, are not cut off)
  assert(
    names('flumserberg').some((n) => /Unterterzen/.test(n)) && names('hoch-ybrig').some((n) => /Weglosen/.test(n)),
    'stations a short walk from the next lift',
  );
  const chable = foot('4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon', /^Châble/);
  const v4 = DAY.valleys(real('4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon'), (p) => ({
    m: 50,
    train: SC.distM(p, chable) < 300,
  }));
  assert(SC.distM(v4[0].ll, chable) < 300, `4 Vallées: ${v4.map((v) => v.name)}`);
  // (no stop near any lift, as in Braunwald, up a funicular: all are compared)
  assert(
    DAY.valleys(real('braunwald'), () => ({ m: DAY.STOP_M + 1, train: false })).length > 0,
    'an area with no stop near',
  );

  const T = (n: string, km: number, dep: number, arr: number, changes = 0) => ({
    v: { lift: 0, name: n, ll: [8, 46] as ExtLL, km, lifts: [] },
    trip: { dep: dep * 60_000, arr: arr * 60_000, changes },
  });
  const order = (l: ReturnType<typeof T>[], soonest?: boolean) =>
    DAY.rankTrips(l, soonest)
      .map((x) => x.v.name)
      .join();
  eq(
    [
      order([T('far', 80, 0, 90), T('near', 80, 60, 90)]),
      order([T('small', 20, 61, 90), T('big', 80, 60, 90)]),
      order([T('small', 20, 75, 90), T('big', 80, 60, 90)]),
      order([T('two', 80, 61, 90, 2), T('one', 80, 60, 90, 1)]),
      order([T('late', 80, 60, 120), T('soon', 80, 50, 100)], true),
      order([]),
    ],
    ['near,far', 'big,small', 'small,big', 'one,two', 'soon,late', ''],
  );
  const j = (dep: number, arr: number) => ({ dep, arr, transfers: 1 }),
    pick = (...a: Parameters<typeof DAY.pickTrip>) =>
      ((x) => x && [x.trip.dep / 1000, x.trip.arr / 1000, !!x.j])(DAY.pickTrip(...a));
  eq(
    [
      pick([j(100, 200), j(150, 260), j(250, 310)], null, 0, 300),
      pick([j(100, 200)], null, 120, 300),
      pick([j(100, 200)], 50, 0, 300),
      pick([j(100, 200), j(150, 190)], null, 0, 500, true),
      pick([j(100, 200)], 60, 0, 500, true),
      pick([j(600, 700)], null, 0, 500, true),
    ],
    [[150, 260, true], null, [250, 300, false], [150, 190, true], [0, 60, false], null],
  );
  // (closed only when no gondola there is open: Le Châble has two)
  const v4a = real('4-vallees-verbier-la-tzoumaz-nendaz-veysonnaz-thyon'),
    other = v4a.lifts.findIndex((l) => l.n === 'Châble - Verbier'),
    says = (o: boolean | null) => v4a.lifts.map((_, i) => (i === v4[0].lift ? false : i === other ? o : null));
  eq(
    [true, false, null].map((o) => DAY.shutAt(v4a, v4[0], says(o))),
    [false, true, true],
  );
  // (a lift named as out of service is no station, nor is the short unnamed chair lift beside it, which leads to the runs only by it)
  const g3 = real('glacier-3000'),
    reusch = g3.lifts.filter((l) => /Reusch/.test(l.n || ''));
  assert(
    reusch.length === 1 &&
      names('glacier-3000', 99).some((n) => /Col du Pillon/.test(n)) &&
      !DAY.valleys(g3, () => null, 99).some((v) => SC.distM(v.ll, reusch[0].c[0]) < SC.REACH_M),
    'Reusch, hors service',
  );
  for (const n of [
    'Reusch - Hors service',
    'Sessellift (ausser Betrieb)',
    'Lift außer Betrieb',
    'stillgelegte Gondel',
    'Funivia fuori servizio',
  ])
    eq(
      DAY.valleys({ ...g3, lifts: g3.lifts.map((l) => ({ ...l, n })) }, () => null),
      [],
      n,
    );
  // (from Verbier, its own gondola too, and still five at most)
  const verbier = [7.2283, 46.0966] as ExtLL,
    from = (start?: ExtLL) =>
      DAY.valleys(v4a, (p) => ({ m: 50, train: SC.distM(p, chable) < 300 }), DAY.MAX_PLANS, start),
    near = (v: { ll: ExtLL }) => SC.distM(v.ll, verbier) <= DAY.NEAR_M;
  assert(
    !from().some(near) &&
      /Médran/.test(from(verbier).find(near)?.name ?? '') &&
      from(verbier).length === DAY.MAX_PLANS &&
      from(verbier)[0].name === v4[0].name &&
      from([6.1423, 46.2102])
        .map((v) => v.lift)
        .join() ===
        from()
          .map((v) => v.lift)
          .join(),
    `from Verbier: ${from(verbier).map((v) => v.name)}`,
  );
});

test('Ski day: the search finds an area by its name, however typed, and by its villages', () => {
  const areas = JSON.parse(fs.readFileSync('data/ski/areas.json', 'utf8')) as { id: string; n: string; b: SC.Box }[];
  const P = new Function('window', `${fs.readFileSync('data/stops/platforms.js', 'utf8')};return window.PLATFORM_DATA`)(
    {},
  ) as { stops: Record<string, [string, string, [number, number][]]> };
  const stops = Object.values(P.stops).map(([n, , e]) => ({
      n: DAY.plain(n),
      at: e.map(([x, y]) => [x / 1e5, y / 1e5] as ExtLL),
    })),
    find = (q: string, s = stops) => DAY.findAreas(areas, q, s).map((a) => a.id);
  for (const [q, ...want] of [
    ['Davos', 'parsenn', 'jakobshorn', 'rinerhorn', 'pischa'],
    ['Klosters', 'parsenn', 'madrisa'],
    ['St. Moritz', 'corviglia-corvatsch-furtschellas', 'st-moritz-zuoz'],
    ['st moritz', 'corviglia-corvatsch-furtschellas', 'st-moritz-zuoz'],
    ['Saas-Fee', 'saas-fee'],
    ['Crans Montana', 'crans-montana'],
    ['Hoch Ybrig', 'hoch-ybrig'],
    ['Hochybrig', 'hoch-ybrig'],
    ['Bettmeralp', 'aletsch-arena'],
    ['Riederalp', 'aletsch-arena'],
    ['Engadin', 'corviglia-corvatsch-furtschellas', 'diavolezza-lagalb', 'scuol-motta-naluns', 'st-moritz-zuoz'],
    ['Pontresina', 'diavolezza-lagalb'],
  ]) {
    const got = find(q);
    assert(
      want.every((id) => got.includes(id)),
      `${q}: ${got}`,
    );
  }
  eq(
    [
      find('Interlaken'),
      find('au').includes('arosa-lenzerheide'),
      find('Saas-Fee')[0],
      find('Saas-Fee', []),
      find('Grächen', []).length,
    ],
    [[], false, 'saas-fee', ['saas-fee'], 1],
  );
});

await testAsync('skiSeason, rideEnd & firstIn (sport-core / sport-area)', async () => {
  for (const [iso, want] of [
    ['2026-11-30T22:59:00Z', false],
    ['2026-11-30T23:00:00Z', true],
    ['2027-04-30T21:59:00Z', true],
    ['2027-04-30T22:00:00Z', false],
  ] as const)
    eq(SC.skiSeason(Date.parse(iso)), want, iso);
  for (const [date, time, d, t, want] of [
    ['', '', '2026-11-30', '23:59', false],
    ['', '', '2026-12-01', '00:00', true],
    ['2026-11-30', '23:59', '2026-11-30', '10:00', false],
    ['2026-12-01', '08:00', '2026-11-30', '10:00', true],
    ['2026-04-01', '08:00', '2026-05-02', '10:00', false],
  ] as const)
    eq(SC.skiSeason(SC.askedAt({ date, time }, fromSwiss(d, t))), want, `${date} ${time}`);
  eq(
    ['08:00', '08:29', '08:30', '12:00', '16:30', '16:45', '22:30'].map((t) =>
      SC.liftHours(fromSwiss('2026-12-22', t)),
    ),
    [false, false, true, true, true, false, false],
    'liftHours',
  );
  eq(
    [SC.liftHours(Date.parse('2027-04-10T06:45:00Z')), SC.liftHours(Date.parse('2027-04-10T14:45:00Z'))],
    [true, false],
    'liftHours in summer time',
  );
  const appStubs: [string, string[]][] = [
    ['map.ts', ['map']],
    ['platforms.ts', ['addMapTap', 'platformPopup']],
    ['state.ts', ['journey', 'popup', 'sameOrigin', 'searchState']],
    ['pill.ts', ['startJourney']],
    ['sheet.ts', ['chainIcon', 'h', 'kBadge', 'kBtn', 'kIcon', 'kSaid', 'nameSpan']],
    ['trip-ends.ts', ['sameEnds', 'showDestinationJourney']],
    ['location.ts', ['hereLately', 'onceHere']],
    ['terrain.ts', ['overDraped']],
    ['journey-nav.ts', ['planLayer']],
  ];
  const srcStubs: [string, string[]][] = [
    ['engine-journey.ts', ['KanteJourney']],
    ['now.ts', ['nowMs']],
    ['theme.ts', ['currentTheme']],
    ['dom.ts', ['mk']],
    ['toast.ts', ['hideToast', 'showToast']],
    ['layers.ts', ['LAYERS']],
  ];
  await withMocks(
    [
      ...appStubs.map(([f, ks]) => [f, stubExports(ks)] as const),
      ...srcStubs.map(([f, ks]) => [f, stubExports(ks), SRC_URL] as const),
      [
        'sheet-content.ts',
        {
          ...stubExports(['connStart', 'placeRow', 'queueSheet', 'refreshList']),
          connEnd: (c: { t1: number }) => c.t1,
          rideCancelled: nothing,
          connBroken: (c: { broken?: boolean }) => !!c.broken,
        },
      ],
      [
        'journey-steps.ts',
        { ...stubExports(['fmtTime', 'stopName']), liveMs: (stop: { live?: number } | null) => stop?.live ?? null },
      ],
    ],
    async () => {
      const { rideEnd, firstIn } = await loadMod('sport-area.ts', EXT_URL);
      type Part = { type: 'ride'; to: { live?: number } } | { type: 'walk'; waitS?: number; kind?: number };
      const ride = (live?: number): Part => ({ type: 'ride', to: { live } }),
        conn = (t0: number, t1: number, broken?: boolean) => ({ t0, t1, parts: [] as Part[], broken });
      const early = conn(1000, 5000, true),
        later = conn(1000, 6000);
      eq(
        [
          rideEnd({ parts: [ride(1_000_000), { type: 'walk' }], t1: 9e9 }),
          rideEnd({ parts: [ride(1_000_000), { type: 'walk', waitS: 1800 }], t1: 9e9 }),
          rideEnd({ parts: [ride(500), { type: 'walk', waitS: 600 }, ride(1_000_000), { type: 'walk' }], t1: 9e9 }),
          rideEnd({ parts: [ride(), { type: 'walk', waitS: 1800 }], t1: 7_000_000 }),
          rideEnd({
            parts: [ride(1_000_000), { type: 'walk', kind: 5 }, { type: 'walk', kind: 6, waitS: 1800 }],
            t1: 4_000_000,
          }),
        ],
        [1_000_000, 2_800_000, 1_000_000, 7_000_000, 4_000_000],
      );
      assert(
        firstIn({ list: [early, later] }, 0)?.c === later &&
          firstIn({ list: [early] }, 0) === null &&
          firstIn({ list: [conn(500, 4000), later] }, 1000)?.c === later,
        'firstIn',
      );
    },
  );
});

await testAsync('a ski route from where you are waits for a new position in place of an old one', async () => {
  const here = [7.75, 46.02],
    dest = { title: 'Hut', ll: [7.76, 46.03] },
    area = { n: 'Zermatt', b: [7.7, 46, 7.8, 46.1], lifts: [], places: [] },
    any = anyProxy();
  let down = true,
    lately: number[] | null = here,
    go: (() => void) | null = null,
    tap = nothing;
  const from: number[][] = [],
    parts: Record<string, (x: object) => unknown> = {};
  const all = (names: string) => stubExports(names.split(' '));
  await withGlobals(
    {
      document: { baseURI: 'http://localhost/', body: any, documentElement: any, activeElement: null },
      ResizeObserver: any,
      getComputedStyle: any,
      innerHeight: 800,
      requestAnimationFrame: nothing,
      HTMLElement: class {},
      HTMLInputElement: class {},
      fetch: async (url: string) => {
        if (down) throw new TypeError('Failed to fetch');
        return {
          ok: true,
          json: async () => (url.endsWith('areas.json') ? [{ id: 'z', n: area.n, b: area.b }] : area),
        };
      },
    },
    () =>
      withMocks(
        [
          ['map.ts', { map: any }],
          ['platforms.ts', all('addMapTap platformPopup')],
          ['pill.ts', all('startJourney')],
          ['terrain.ts', all('overDraped')],
          ['journey-nav.ts', all('planLayer')],
          ['state.ts', { journey: {}, popup: {}, sameOrigin: nothing, searchState: {} }],
          ['trip-ends.ts', all('sameEnds showDestinationJourney')],
          [
            'sheet.ts',
            {
              ...all('chainIcon h kBadge kIcon kSaid nameSpan'),
              kBtn: (_: string, __: null, run: () => void) => ((tap = run), any),
            },
          ],
          ['sheet-content.ts', all('connBroken connEnd connStart placeRow queueSheet refreshList rideCancelled')],
          ['journey-steps.ts', all('fmtTime liveMs stopName')],
          [
            'location.ts',
            {
              hereLately: () => lately,
              onceHere: (run: () => void) => {
                go = run;
              },
            },
          ],
          ['engine-journey.ts', all('KanteJourney'), SRC_URL],
          ['now.ts', all('nowMs'), SRC_URL],
          ['theme.ts', all('currentTheme'), SRC_URL],
          ['dom.ts', all('mk'), SRC_URL],
          ['toast.ts', all('hideToast showToast'), SRC_URL],
          ['layers.ts', all('LAYERS'), SRC_URL],
          ['extensions/host.ts', all('attrs dropMap mapOn section switchRow'), SRC_URL],
        ],
        async () => {
          const { activateSportArea } = await loadMod('sport-area.ts?here', EXT_URL);
          const start = () =>
            activateSportArea(
              {
                signal: { aborted: false },
                storage: { get: () => null },
                layer: () => any,
                listen: nothing,
                onDispose: nothing,
                contribute: (slot: string, fn: (x: object) => unknown) => {
                  parts[slot] = fn;
                },
              },
              new Proxy(
                {
                  id: 'ski',
                  mainLayersIds: [],
                  dimLines: [],
                  presets: [{ kmh: 20, name: 'Easy' }],
                  defaultSpeed: { kmh: 20 },
                  track: any,
                  areasAt: (list: object[]) => list,
                  beforePlan: undefined,
                  routeOptions: (_: object, p: number[]) => (from.push(p), []),
                } as Record<string, unknown>,
                { get: (o, k) => (k in o ? o[k as string] : any) },
              ),
            );
          eq(
            await start().then(
              () => null,
              (e: { failure?: string }) => e.failure,
            ),
            'offline',
            'no connection for the list of areas: the host is told so',
          );
          down = false;
          await start();
          parts['place.actions']({ title: dest.title, lngLat: dest.ll, where: 'popup' });
          tap();
          await settle();
          assert(!!go && !from.length, 'waited for');
          lately = [7.77, 46.05];
          go!();
          await settle();
          eq(from, [[7.77, 46.05]], 'from the new one');
          lately = null;
          tap();
          go!();
          await settle();
          eq(from.length, 1, 'none, and the last one too old: from nowhere');
        },
      ),
  );
});

test('Ski busyness: lift matching, resorts, waits, freshness & TTL', () => {
  const theirs: RadarLift[] = [
    { name: 'P1 • Zermatt - Furi (Matterhorn-Express)', type: 'gondola', status: 'open' },
    { name: 'O1 • Zermatt - Furi (Pendelbahn)', type: 'cable_car', status: 'open' },
    { name: 'U1 • Furgg - Sandiger Boden', type: 'chairlift', status: 'closed' },
    { name: '3S • Matterhorn Glacier Ride II', type: 'gondola', status: 'open' },
  ];
  const lf = (n: string | undefined, k: string): Lift => ({
    n,
    k,
    c: [
      [7.75, 46],
      [7.76, 46.01],
    ],
  });
  const one = (n: string, t: string) =>
    SKI.matchLifts([lf(n, 'gondola')], [{ name: t, type: 'gondola', status: 'open' }])[0];
  const pc = (c: Lift['c'], j?: 1): Lift => ({ n: 'Furgg - Sandiger Boden', k: 'chair_lift', c, j });
  const r = (id: string, lat: number, lon: number, linked_area: string | null = null, country = 'ch'): RadarResort => ({
    id,
    country,
    name: id,
    location: { lat, lon },
    linked_area,
  });
  const resorts = [
    r('adelboden', 46.49, 7.56, 'adelboden-lenk'),
    r('zermatt', 46.02, 7.75),
    r('saas-fee', 46.11, 7.93),
    r('cervinia', 45.94, 7.63, null, 'it'),
    r('near', 45.99, 7.85),
  ];
  const at = (iso: string, kind = 'gondola') => SKI.estimateWait(kind, new Date(iso)),
    tue = (hm: string, kind?: string) => at(`2027-01-12T${hm}:00Z`, kind);
  const sat = (hm: string) => at(`2027-01-16T${hm}:00Z`),
    noon = Date.parse('2026-12-12T11:00:00Z');
  eq(
    [
      SKI.matchLifts(
        [
          lf('Zermatt - Furi', 'gondola'),
          lf('Zermatt - Furi', 'cable_car'),
          lf('Furgg - Sandiger Boden', 'chair_lift'),
          lf('Matterhorn Glacier Ride II', 'gondola'),
          lf('Furi - Trockener Steg', 'gondola'),
          lf(undefined, 'chair_lift'),
        ],
        theirs,
      ),
      SKI.matchLifts([lf('Matterhorn-Express', 'gondola')], theirs)[0],
      one('Plateau Rosa 3', 'X4 • Plateau Rosa 1'),
      one('Plateau Rosa 3', 'X4 • Plateau Rosa 3'),
      one('Matterhorn Glacier Ride I', '3S • Matterhorn Glacier Ride II'),
      one('Bambino II', 'B • Bambino 02'),
      one('Bambino II', 'B • Bambino Ⅰ'),
      one('Matterhorn Glacier Ride', '3S • Matterhorn Glacier Ride II'),
      SKI.matchLifts(
        [
          pc(
            [
              [7.7, 46.02],
              [7.7, 46.03],
            ],
            1,
          ),
          pc(
            [
              [7.7, 46.01],
              [7.7, 46.02],
            ],
            1,
          ),
          pc([
            [7.7, 46],
            [7.7, 46.01],
          ]),
        ],
        theirs,
      ),
      SKI.matchLifts(
        [lf('Skilift Oberdorf', 'platter')],
        [{ name: 'F • Zauberteppich Oberdorf', type: 'carpet', status: 'open' }],
      )[0],
      SKI.resortsFor('adelboden-lenk', [0, 0, 1, 1], resorts).map((x) => x.id),
      SKI.resortsFor('zermatt', [7.65, 45.93, 7.84, 46.03], resorts).map((x) => x.id),
      SKI.keepUntil(noon, ['2026-12-12T09:40:00+01:00']),
      SKI.keepUntil(noon, ['2026-12-12T09:40:00+01:00', '2026-12-11T23:30:00Z']),
      SKI.keepUntil(noon, []),
      SKI.keepUntil(noon, null),
    ],
    [
      [0, 1, 2, 3, -1, -1],
      0,
      -1,
      0,
      -1,
      0,
      -1,
      0,
      [2, 2, 2],
      -1,
      ['adelboden'],
      ['zermatt', 'near'],
      noon + SKI.RADAR_TTL,
      Date.parse('2026-12-12T11:30:00Z'),
      noon + SKI.RADAR_TTL,
      noon + SKI.RETRY_MS,
    ],
  );
  // (a lift by its brand, beside one of the same two ends: the first Matterhorn Express, not the ones further up; the old cable car stays closed, the station does not)
  const real = JSON.parse(fs.readFileSync('data/ski/zermatt-breuil-cervinia.json', 'utf8')) as SkiArea,
    furi = [theirs[0], { ...theirs[1], status: 'closed' }],
    m = SKI.matchLifts(real.lifts, furi);
  const nth = (n: string) => real.lifts.findIndex((l) => l.n === n),
    open = m.map((j) => (j < 0 ? null : furi[j].status === 'open')),
    old = nth('Zermatt - Furi');
  eq(
    [
      [
        'Matterhorn Express 1',
        'Matterhorn Express 2',
        'Matterhorn Express 3',
        'Matterhorn Express 4',
        'Zermatt - Furi',
      ].map((n) => m[nth(n)]),
      DAY.shutAt(real, { lift: old, name: '', ll: real.lifts[old].c[0], km: 1, lifts: [] }, open),
    ],
    [[0, -1, -1, -1, 1], false],
    'Zermatt - Furi',
  );
  // (no time of its own, as Davos and Engelberg: when it was read)
  const readAt = '2026-12-12T09:40:00+01:00',
    none = SKI.reportTime({ updated_at: null, fetched_at: readAt });
  eq(
    [
      none,
      SKI.isFresh(none.at, noon),
      SKI.reportTime({ updated_at: '2026-12-12T08:00:00+01:00', fetched_at: readAt }),
      SKI.isFresh(SKI.reportTime({ updated_at: '2026-12-10T08:00:00+01:00', fetched_at: readAt }).at, noon),
      SKI.isFresh(SKI.reportTime({}).at, noon),
    ],
    [{ at: readAt, own: false }, true, { at: '2026-12-12T08:00:00+01:00', own: true }, false, false],
    'reportTime',
  );
  eq(
    ['06:00', '08:30', '21:30'].map((hm) => SKI.waitS('gondola', new Date(`2027-01-12T${hm}:00Z`))),
    [120, tue('08:30') * 60, 120],
    'no estimate at night: the usual wait',
  );
  assert(
    !tue('06:00') &&
      !tue('17:00') &&
      sat('08:30') > tue('08:30') &&
      tue('08:30') > tue('11:30') &&
      tue('08:30') > tue('08:30', 'drag_lift') &&
      at('2027-02-13T08:30:00Z', 'cable_car') <= 25 &&
      SKI.isFresh('2026-12-12T09:40:00+01:00', noon) &&
      !SKI.isFresh('2026-12-11T13:40:00+01:00', noon) &&
      !SKI.isFresh(undefined, noon) &&
      !SKI.isFresh('soon', noon),
  );
});

if (fs.existsSync('data/ski/areas.json')) {
  test('real ski/ areas & ski/maps.json validation', () => {
    const { all, boxes } = checkRealAreas<SkiArea>(
      'data/ski',
      (c) => c.length,
      (d, a, b) => SKI.skiRoute(d, a, b, SKI.DEFAULT_PREFS),
      (d, a, b) => SKI.skiRouteOptions(d, a, b, SKI.DEFAULT_PREFS.kmh),
      2 * SC.REACH_M + SC.JOIN_M + 1,
    );
    assert(
      ![...all].flatMap(([id, d]) =>
        d.places.filter((p) => SKI.areasAt(boxes, all, p.c, SC.REACH_M / 111_195)[0]?.id !== id),
      ).length,
    );
    const maps: Record<string, AreaMaps> = JSON.parse(fs.readFileSync('data/ski/maps.json', 'utf8'));
    const known = (id: string) =>
      ((d) =>
        [...d.lifts, ...d.pistes]
          .flatMap((l) => l.c)
          .concat(d.places.map((p) => p.c))
          .map(String))(all.get(id)!);
    for (const [id, entry] of Object.entries(maps)) {
      const list = [entry].flat();
      assert(
        all.has(id) &&
          list.length > 0 &&
          list.every(
            (e) => /^https:\/\//.test(e.url) && Object.keys(e).every((k) => ['url', 'w', 'h', 'p'].includes(k)),
          ),
        id,
      );
      for (const m of list) {
        if (!('p' in m)) {
          assert(Object.keys(m).join() === 'url', id);
          continue;
        }
        const errs = m.p.map(([lon, lat, x, y], i) =>
          ((p) => Math.hypot(p[0] - x, p[1] - y))(SKI.mapPixel({ ...m, p: m.p.filter((_, j) => j !== i) }, [lon, lat])),
        );
        const miss = [...errs].sort((a, b) => a - b)[m.p.length >> 1],
          at = new Set(
            Object.keys(maps)
              .filter((i) => [maps[i]].flat().some((e) => e.url === m.url))
              .flatMap(known),
          );
        assert(
          m.p.length >= 4 &&
            new Set(m.p.map(([lon, lat]) => `${lon},${lat}`)).size === m.p.length &&
            m.p.every(([, , x, y]) => x >= 0 && x <= m.w && y >= 0 && y <= m.h) &&
            errs.every(Number.isFinite) &&
            miss < m.w * 0.06 &&
            m.p.every(([lon, lat]) => at.has(`${lon},${lat}`)),
          id,
        );
      }
    }
  });
}

const evListing = (id: string, more: Partial<EventListing>): EventListing => ({
  id,
  cat: 'community',
  title: id,
  coordinates: [8.5, 47.4],
  city: 'Zürich',
  venue: 'Haus',
  when: 'Tuesdays',
  about: '',
  audience: '',
  tags: [],
  url: '',
  ...more,
});
interface EventsMod {
  visibleEvents(): { properties: { id: string } }[];
  mountEventPage(ctx: object): void;
  openEvent(id: string): void;
  EVENTS: { reset(): void };
}
let eventsLoaded = 0;
Object.defineProperty(globalThis, 'navigator', { value: globalThis.navigator, configurable: true, writable: true });
/** The Events add-on over a stubbed app: `el(id)` is an element of its page, `calls` what it asked of the app. */
async function withEvents(
  list: EventListing[],
  fn: (e: {
    EV: EventsMod;
    prefs: { tags: string[]; newcomer: boolean };
    search: { tripStart: object | null };
    clock: { ms: number };
    calls: unknown[][];
    el(id: string): Record<string, unknown>;
    tap(id: string): void;
  }) => Promise<void>,
) {
  const prefs = { tags: [] as string[], newcomer: false },
    search = { tripStart: null as object | null, category: null },
    clock = { ms: Date.now() },
    calls: unknown[][] = [];
  const els = new Map<string, Record<string, unknown>>(),
    taps = new Map<string, () => void>();
  const el = (id: string) =>
    els.get(id) ??
    els
      .set(id, {
        id,
        hidden: false,
        textContent: '',
        children: [],
        style: { setProperty: nothing },
        parentElement: {},
        addEventListener: (_: string, f: () => void) => taps.set(id, f),
        insertAdjacentHTML: nothing,
        replaceChildren: nothing,
        focus: nothing,
      })
      .get(id)!;
  const page = {
    querySelector: (q: string) => el(q.slice(1)),
    classList: { toggle: nothing },
    setAttribute: nothing,
    remove: nothing,
  };
  const said =
    (name: string) =>
    (...a: unknown[]) => {
      calls.push([name, ...a]);
    };
  await withMocks(
    [
      ['maplibre-gl', { Marker: class {} }, 'pkg'],
      ['sheet.ts', { h: nothing }],
      ['map.ts', { map: {} }],
      ['state.ts', { journey: {}, searchState: search }],
      [
        'location.ts',
        {
          onPosition: said('position'),
          onPositionError: said('no position'),
          inSwitzerland: ([lng]: ExtLL) => lng > 6 && lng < 10.5,
        },
      ],
      ['trip-ends.ts', { blurSearch: nothing, showDestinationJourney: said('plan') }],
      ['platforms.ts', { closeBoard: nothing }],
      ['overlays.ts', { overlayGroups: () => [], OVERLAY_MIN_ZOOM: 12, setMenu: nothing }],
      ['categories.ts', { exitCategory: nothing }],
      ['search-places.ts', { searchOrigin: nothing }],
      ['extensions/host.ts', { hashId: nothing, mapOn: nothing, section: nothing, switchRow: nothing }, SRC_URL],
      ['toast.ts', { showToast: nothing }, SRC_URL],
      [
        'settings.ts',
        { SETTINGS: { eventTags: () => prefs.tags, prefs: () => ({ newcomer: prefs.newcomer }) } },
        SRC_URL,
      ],
      ['now.ts', { nowMs: () => clock.ms }, SRC_URL],
    ],
    () =>
      withGlobals(
        {
          window: { isSecureContext: true, COMMUNITY_PROGRAMMES: list },
          document: { createElement: () => ({ firstElementChild: page }), getElementById: () => ({ before: nothing }) },
        },
        async () => {
          const EV: EventsMod = await loadMod(`events/index.ts?${++eventsLoaded}`, EXT_URL); // a fresh one, bound to these stubs
          EV.EVENTS.reset();
          EV.mountEventPage({
            onDispose: nothing,
            readAddress: nothing,
            layer: () => ({ open: nothing, close: nothing, closed: nothing }),
          });
          await fn({ EV, prefs, search, clock, calls, el, tap: (id) => taps.get(id)!() });
        },
      ),
  );
}

group('Events (extensions/events)');
await testAsync('which events show for the options turned on', async () => {
  await withEvents(
    [
      evListing('wom', { tags: ['women', 'language'] }),
      evListing('lang', { tags: ['language'] }),
      evListing('meal', { tags: ['free-food'] }),
      evListing('plain', {}),
    ],
    async ({ EV, prefs }) => {
      const seen = (tags: string[], newcomer = false) => {
        Object.assign(prefs, { tags, newcomer });
        return EV.visibleEvents()
          .map((f) => f.properties.id)
          .filter((id) => ['wom', 'lang', 'meal', 'plain'].includes(id))
          .join();
      };
      eq(
        [seen(['women']), seen(['newcomers', 'language'], true), seen(['free-food']), seen([])],
        ['wom', 'wom,lang', 'meal', 'meal,plain'],
      );
    },
  );
});

await testAsync('Show journey without a position in Switzerland', async () => {
  await withEvents([evListing('one', {})], async ({ EV, search, calls, el, tap }) => {
    const at = (longitude: number) => ({ coords: { longitude, latitude: 47.4, accuracy: 10 }, timestamp: Date.now() });
    const go = async (geolocation: object | undefined) => {
      calls.length = 0;
      EV.openEvent('one');
      await withGlobals({ navigator: { geolocation } }, async () => tap('evShowJourney'));
      return calls.map(([what]) => what).join();
    };
    const found = (lng: number) => ({ getCurrentPosition: (ok: (p: object) => void) => ok(at(lng)) });
    const fails = (code: number) => ({ getCurrentPosition: (_: unknown, no: (e: object) => void) => no({ code }) });
    eq(
      [await go(found(8.5)), await go(found(2.35)), await go(fails(1)), await go(fails(3)), await go(undefined)],
      ['position,plan', 'position,plan', 'no position,plan', 'no position,plan', 'plan'],
    );
    eq((calls[0][1] as { lngLat: LngLat }).lngLat, [8.5, 47.4]);
    search.tripStart = { title: 'Bern' };
    eq(await go(fails(1)), 'plan', 'a picked start needs no position');
    search.tripStart = null;
    let late = nothing;
    eq(
      await go({
        getCurrentPosition: (ok: (p: object) => void) => {
          late = () => ok(at(8.5));
        },
      }),
      '',
    );
    EV.openEvent('one');
    late();
    assert(!calls.length && el('evShowJourney').disabled === false, 'a position for a page left since plans nothing');
  });
});

await testAsync('Show journey arrives by the start of an event ahead', async () => {
  await withEvents(
    [
      evListing('dated', { when: '23 Nov 2026 · 14:00–16:00' }),
      evListing('early', { when: '3 Mar 2027 · 9:30–11:00' }),
      evListing('weekly', { when: 'Tuesdays 18:00–20:00' }),
      evListing('vague', { when: '23 Nov 2026 · 14 - 19 Uhr' }),
      evListing('wrong', { when: '31 Feb 2027 · 14:00–16:00' }),
    ],
    async ({ EV, search, clock, calls, tap }) => {
      search.tripStart = { title: 'Bern' };
      const query = (id: string, iso: string) => {
        clock.ms = Date.parse(iso);
        EV.openEvent(id);
        tap('evShowJourney');
        return (calls.at(-1)![4] as { query: object } | undefined)?.query;
      };
      eq(
        [query('dated', '2026-11-23T12:59:00Z'), query('early', '2026-11-23T12:59:00Z')],
        [
          { mode: 'arr', date: '2026-11-23', time: '14:00' },
          { mode: 'arr', date: '2027-03-03', time: '09:30' },
        ],
      );
      eq(
        [
          query('dated', '2026-11-23T13:00:00Z'),
          ...['weekly', 'vague', 'wrong'].map((id) => query(id, '2026-11-01T12:00:00Z')),
        ],
        Array(4).fill(undefined),
      );
    },
  );
});

await testAsync('the page of a past event says it is over', async () => {
  await withEvents(
    [
      evListing('dated', { through: '2026-11-23T23:59:59+01:00' }),
      evListing('weekly', {}),
      evListing('ends', { when: '23 Nov 2026 · 14:00–16:00' }),
      evListing('open', { when: '23 Nov 2026 · 14:00' }),
      evListing('night', { when: '23 Nov 2026 · 20:00–01:00' }),
      evListing('series', { when: '23 Nov 2026 · 14:00–16:00, then every Monday' }),
    ],
    async ({ EV, clock, el }) => {
      const over = (id: string, iso: string) => {
        clock.ms = Date.parse(iso);
        EV.openEvent(id);
        return [!el('evOver').hidden, el('evShowJourney').hidden];
      };
      eq(
        [
          over('dated', '2026-11-23T22:59:00Z'),
          over('dated', '2026-11-23T23:00:00Z'),
          over('weekly', '2026-11-23T23:00:00Z'),
        ],
        [
          [false, false],
          [true, true],
          [false, false],
        ],
      );
      eq(
        [
          ['ends', '2026-11-23T14:59:00Z'],
          ['ends', '2026-11-23T15:01:00Z'],
          ['open', '2026-11-23T22:59:00Z'],
          ['open', '2026-11-23T23:01:00Z'],
          ['night', '2026-11-23T23:59:00Z'],
          ['night', '2026-11-24T00:01:00Z'],
          ['series', '2027-01-01T12:00:00Z'],
        ].map(([id, iso]) => over(id, iso)[0]),
        [false, true, false, true, false, true, false],
      );
    },
  );
});

group('Hiking (hikes.ts)');
test('the gaps between tracks and segments are not walked', () => {
  const pt = (lat: number, tag = 'trkpt') => `<${tag} lat="${lat}" lon="8"/>`,
    seg = (...lats: number[]) => `<trkseg>${lats.map((l) => pt(l)).join('')}</trkseg>`;
  const km = (body: string) => ((g) => +HK.hikeKm(g.points, g.gapKm).toFixed(1))(HK.parseGpx(`<gpx>${body}</gpx>`)!);
  eq(
    [
      km(`<trk>${seg(47, 47.01)}${seg(47.11, 47.12)}</trk>`),
      km(`<trk>${seg(47, 47.01)}</trk><trk>${seg(47.11, 47.12)}</trk>`),
      km(`<trk>${seg(47, 47.01, 47.02)}</trk>`),
      km(`<trk>${seg(47, 47.01)}<trkseg><trkpt lat="0" lon="0"/>${pt(47.11)}${pt(47.12)}</trkseg></trk>`),
      km(`<rte>${pt(47, 'rtept')}${pt(47.02, 'rtept')}</rte>`),
    ],
    [2.2, 2.2, 2.2, 2.2, 2.2],
  );
});
test('a thinned hike stays as long as its parts', () => {
  // A long part, then a short one far off at the end or in the middle, which thinning drops or cuts.
  const line = (n: number, lat: number) => Array.from({ length: n }, (_, i): HK.HikePoint => [8, lat + i / 1e5]);
  for (const parts of [
    [line(3000, 47), line(3, 47.5)],
    [line(3000, 47), line(2, 47.5), line(3000, 47.03)],
    [line(2, 47.5), line(3000, 47)],
  ]) {
    const pts = parts.flat(),
      walked = parts.reduce((km, p) => km + HK.hikeKm(p), 0),
      gap = HK.hikeKm(pts) - walked;
    for (const max of [1500, 7]) {
      const kept = HK.thinHike(pts, max),
        km = HK.hikeKm(kept, HK.keptGapKm(pts, gap, kept));
      assert(Math.abs(km - walked) < 0.05, `${km} km for ${walked}`);
    }
  }
  eq(HK.keptGapKm(line(9, 47), 0, line(3, 47)), 0);
});
test('heights all the same are no heights', () => {
  const at = (...hs: number[]) => HK.ownHeights(hs.map((h, i): HK.HikePoint => [8, 47 + i / 1e3, h]));
  eq([at(0, 0, 0), at(512, 512), at(0, 0, 5), at()], [[], [], [0, 0, 5], []]);
});
test('GPX parsing, CDATA/namespaces/speed, decoding, routeSign, splitTitle, thinning, climb, DIN time, LV95', () => {
  const P2 = '<trkpt lat="47" lon="8"/><trkpt lat="47.01" lon="8.01"/>',
    gpx = (b: string) => HK.parseGpx(`<gpx>${b}</gpx>`);
  const g1 = HK.parseGpx(
    '<?xml version="1.0"?><gpx><metadata><name>File</name></metadata><trk><name>Gurten &amp; back</name>' +
      '<trkseg><trkpt lat="46.919" lon="7.439"><ele>560.5</ele></trkpt><trkpt lon=\'7.440\' lat=\'46.920\'/></trkseg>' +
      '<trkseg><trkpt lat="46.921" lon="7.441"><ele>600</ele><time>x</time></trkpt></trkseg></trk></gpx>',
  )!;
  const g2 = gpx(
    '<metadata><name><![CDATA[Rundweg]]></name></metadata><rte><rtept lat="47" lon="8"/><rtept lat="47.01" lon="8.01"/></rte>',
  )!;
  const gc = gpx(
    `<!-- <name>Old</name> <trkpt lat="10" lon="10"/> --><trk><name>Real</name><trkseg>${P2}</trkseg></trk>`,
  )!;
  const gns = HK.parseGpx(
    '<gpx:gpx xmlns:gpx="x"><gpx:trk><gpx:name><![CDATA[A &amp; B]]></gpx:name><gpx:trkseg>' +
      '<gpx:trkpt lat="47" lon="8"><gpx:ele >1000,5</gpx:ele ></gpx:trkpt ><gpx:trkpt lat="0" lon="0"/><gpx:trkpt lat="47.1" lon="8.1"/></gpx:trkseg></gpx:trk></gpx:gpx>',
  )!;
  const gCd = HK.parseGpx(
    '<gpx><metadata><desc><![CDATA[<trkpt lat="10" lon="10"/>]]></desc></metadata><trk><name><![CDATA[Real]]></name><trkseg>' +
      '<trkpt lat="47" lon="8"><desc><![CDATA[<p>see <trkpt lat="40" lon="2"></trkpt></p>]]></desc></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>' +
      '<extensions><![CDATA[<trkpt lat="45" lon="5"/><trkpt lat="45.1" lon="5.1"/>',
  )!;
  const gCd2 = gpx(
    '<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata><trk><name>Real</name>' +
      '<trkseg><trkpt lat="47" lon="8"><ele>5<![CDATA[00]]></ele></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>',
  )!;
  const gEnt = gpx(
    '<trk><trkseg><trkpt lat="47" lon="8"><name>Bench</name></trkpt><trkpt lat="" lon=""/>' +
      '<trkpt lat="47.01" lon="8.01"/></trkseg></trk><metadata><name>A &#9999999; &toString; b</name></metadata>',
  )!;
  for (const [body, want] of [
    ['<metadata><author><name>Max</name></author></metadata>', ''],
    ['<metadata><link href="a"/><name>Gurten</name><link href="b"><text>B</text></link></metadata>', 'Gurten'],
    ['<metadata/><wpt lat="47" lon="8"><name>Parking</name></wpt>', ''],
    ['<metadata><time>t</time></metadata ><wpt lat="47" lon="8"><name>Parking</name></wpt>', ''],
    ['<metadata><desc><![CDATA[Note <!-- unfinished]]></desc><name>Rigi</name></metadata>', 'Rigi'],
    ['<metadata><name>Tour: <![CDATA[A & B]]> &amp; C</name></metadata>', 'Tour: A & B & C'],
    ['<metadata><x:name-en>Wrong</x:name-en><name>Right</name></metadata>', 'Right'],
    ['<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata>', ''],
  ] as const)
    eq(gpx(`${body}<trk><trkseg>${P2}</trkseg></trk>`)?.name, want);
  const t0 = performance.now();
  for (const xml of [
    '<trk><trkseg>' + '<trkpt '.repeat(100000) + '</trkseg></trk>',
    '<trk><trkseg><trkpt lat="47" lon="8.1">' + '<ele '.repeat(100000) + '</trkpt>' + P2 + '</trkseg></trk>',
    '<trkpt lat="47" lon="8">'.repeat(40000),
  ])
    gpx(xml);
  const bigPts = Array.from(
    { length: 4000 },
    (_, i) => `<!-- c ${i} --><trkpt lat="47.${i}" lon="8"><desc><![CDATA[d]]></desc></trkpt>`,
  ).join('');
  const parsedBig = gpx('<trk><trkseg>' + bigPts + '<!-- x -->'.repeat(60000) + '</trkseg></trk>')!;
  const s = '<gpx><trk><name>Grüebli</name></trk></gpx>',
    le = new Uint8Array([0xff, 0xfe, ...[...s].flatMap((c) => [c.charCodeAt(0), 0])]);
  const latin = '<?xml version="1.0" encoding="ISO-8859-1"?>' + s,
    lying = '<?xml version="1.0" encoding="utf-16"?>' + s;
  const th = HK.thin(
      Array.from({ length: 1000 }, (_, i) => i),
      10,
    ),
    [e, n] = HK.toLv95(7.438632495, 46.951082877);
  const ptsH = Array.from(
    { length: 8995 },
    (_, i): HK.HikePoint => (i % 6 ? [8, 47 + i / 1e5, 500 + i / 10] : [8, 47 + i / 1e5]),
  );
  const thH = HK.thinHike(ptsH, 1500),
    oh = HK.ownHeights(
      Array.from({ length: 1496 }, (_, i): HK.HikePoint => (i && i % 5 === 0 ? [8, 47] : [8, 47, 500 + i])),
    );
  assert(
    g1.name === 'Gurten & back' &&
      g1.points.length === 3 &&
      g1.points[0][2] === 560.5 &&
      g1.points[1].length === 2 &&
      g2.points.length === 2 &&
      g2.name === 'Rundweg' &&
      !gpx('<wpt lat="47" lon="8"/>') &&
      !HK.parseGpx('not xml') &&
      !gpx('<trkpt lat="91" lon="8"/><trkpt lat="x" lon="8"/>') &&
      gpx(
        '<trk><name>Rec</name><trkseg/></trk><rte><name>Plan</name><rtept lat="47" lon="8"/><rtept lat="47.1" lon="8.1"/></rte>',
      )!.name === 'Plan' &&
      gpx(`<trk><extensions><x:c>M</x:c></extensions><name>Garmin</name><trkseg>${P2}</trkseg></trk>`)!.name ===
        'Garmin' &&
      HK.parseGpx(`<gpx version="1.0"><name>Napf</name><trk><trkseg>${P2}</trkseg></trk></gpx>`)!.name === 'Napf' &&
      gc.name === 'Real' &&
      gc.points.length === 2 &&
      gns.points.length === 2 &&
      gns.points[0][2] === 1000.5 &&
      gns.name === 'A &amp; B' &&
      HK.parseGpx(
        `<g:gpx><g:metadata><g:author><g:name>Max</g:name></g:author></g:metadata><g:trk><g:trkseg>${P2}</g:trkseg></g:trk></g:gpx>`,
      )!.name === '' &&
      HK.parseGpx(
        `<g:gpx version="1.0"><g:wpt lat="47" lon="8"><g:name>Parking</g:name></g:wpt><g:trk><g:trkseg>${P2}</g:trkseg></g:trk></g:gpx>`,
      )!.name === '' &&
      gCd.name === 'Real' &&
      gCd.points.length === 2 &&
      gCd.points[0][1] === 47 &&
      gCd.points[1][1] === 47.01 &&
      gCd2.name === 'Real' &&
      gCd2.points[0][2] === 500 &&
      gEnt.points.length === 2 &&
      gEnt.name === 'A &#9999999; &toString; b' &&
      parsedBig.points.length === 4000 &&
      performance.now() - t0 < 2000 &&
      HK.decodeGpx(le) === s &&
      HK.decodeGpx(Uint8Array.from(latin, (c) => c.charCodeAt(0))) === latin &&
      HK.decodeGpx(new TextEncoder().encode(s)) === s &&
      HK.decodeGpx(new TextEncoder().encode(lying)) === lying &&
      HK.routeSign('s:38.01')!.kind === 'Regional' &&
      HK.routeSign('s:379.00')!.kind === 'Local' &&
      HK.routeSign('g:abc') === null &&
      HK.routeSign('s:x') === null &&
      HK.splitTitle('Aareweg').stretch === '' &&
      HK.splitTitle('(Only brackets)').name === '(Only brackets)' &&
      HK.splitTitle('Säntis (2502 m)').name === 'Säntis (2502 m)' &&
      HK.splitTitle('Track (1)').stretch === '' &&
      th.length === 10 &&
      th[0] === 0 &&
      th[9] === 999 &&
      HK.thin([1, 2], 10).length === 2 &&
      HK.thinHike(
        [
          [8, 47],
          [8.1, 47.1],
        ],
        1,
      ).length === 1 &&
      !HK.thinHike([[8, 47]], 0).length &&
      thH.length === 1500 &&
      thH[0][1] === ptsH[0][1] &&
      thH[1499][1] === ptsH[8994][1] &&
      thH.every((p) => p[2] != null && Math.abs(p[2] - (500 + (p[1] - 47) * 1e4)) < 1) &&
      HK.thinHike(
        Array.from({ length: 3000 }, (_, i): HK.HikePoint => [8, 47 + i / 1e5]),
        1500,
      ).every((p) => p.length === 2) &&
      oh.length === 300 &&
      oh.every(Number.isFinite) &&
      Math.abs(
        HK.hikeKm([
          [7.44, 46.95],
          [7.44, 46.96],
        ]) - 1.112,
      ) < 0.01 &&
      Math.abs(e - 2600000) < 2 &&
      Math.abs(n - 1200000) < 2,
  );
  eq(
    [
      HK.routeSign('s:2.09'),
      HK.splitTitle('Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)'),
      HK.joinParts([
        [
          [0, 0],
          [1, 0],
        ],
        [
          [2, 0],
          [1, 0],
        ],
        [
          [-1, 0],
          [0, 0],
        ],
      ]),
      HK.joinParts([
        [
          [0, 0],
          [1, 0],
        ],
        [
          [2, 0],
          [3, 0],
        ],
        [
          [1, 0],
          [2, 0],
        ],
      ]).map((p) => p[0]),
      HK.joinParts([]).length,
      HK.climb([500, 501, 500, 501, 500]),
      HK.climb([500, 600, 550, NaN, 700]),
      HK.hikeMinutes(8, 0, 0),
      HK.hikeMinutes(4, 600, 0),
      HK.formatDuration(152),
      HK.formatDuration(120),
      HK.formatDuration(2),
    ],
    [
      { n: 2, kind: 'National' },
      { name: 'Gantrisch-Panoramaweg', stretch: 'Plaffeien (Zollhaus) – Gurnigelbad' },
      [
        [-1, 0],
        [0, 0],
        [0, 0],
        [1, 0],
        [1, 0],
        [2, 0],
      ],
      [0, 1, 1, 2, 2, 3],
      0,
      { up: 0, down: 0 },
      { up: 250, down: 50 },
      120,
      150,
      '2 h 30 min',
      '2 h',
      '5 min',
    ],
  );
});

/** Trails in kilometres east and north of 8, 47. */
const hikeLine = (...xy: [number, number][]): HP.Line => {
  const corners = xy.map(([x, y]) => offset([8, 47], x * 1000, y * 1000)),
    at = cumKm(corners),
    n = Math.round(at.at(-1)! / 0.02);
  const pts = Array.from({ length: n + 1 }, (_, i) => pointAtKm(corners, at, (at.at(-1)! * i) / n));
  return { pts, cum: cumKm(pts) };
};
/** Walks `kms` one after the other at 4 km/h, a fix every 10 s and a few metres off; `gapS`: how long the phone was away before. */
const hikeWalk = (line: HP.Line, kms: [from: number, to: number, gapS?: number][], walk: HP.Walk | null = null) => {
  let t = walk?.seen ?? 1e12,
    i = 0;
  const seen: (HP.Progress | null)[] = [];
  for (const [from, to, gapS = 10] of kms) {
    t += (gapS - 10) * 1000;
    const n = Math.max(1, Math.round(Math.abs(to - from) / (4 / 360)));
    for (let k = 0; k <= n; k++) {
      const ll = offset(
        pointAtKm(line.pts, line.cum, from + ((to - from) * k) / n),
        6 * Math.sin(++i),
        6 * Math.cos(i * 1.7),
      );
      walk = HP.follow(line, walk, { ll, acc: 10, t: (t += 10_000) });
      seen.push(walk && HP.progressOf(line, walk));
    }
  }
  return { walk: walk!, seen, last: seen.at(-1) };
};
const hikeSays = (p: HP.Progress | null | undefined) =>
  p ? `${p.left.toFixed(1)} left, ${p.dir > 0 ? 'to the end' : 'to the start'}${p.arrived ? ', there' : ''}` : 'unsure';
const LOOP = hikeLine([0, 0], [2, 0], [2, 2], [0, 2], [0, 0]); // 8 km
const BACK = hikeLine([0, 0], [4, 0], [0, 0]); // 4 km there, 4 km back
const ZIGZAG = hikeLine(
  [-0.5, 0],
  [0.15, 0],
  [0.15, 0.015],
  [0, 0.015],
  [0, 0.03],
  [0.15, 0.03],
  [0.15, 0.045],
  [0, 0.045],
  [0, 0.06],
  [0.5, 0.06],
); // legs 150 m long, 15 m apart
const HAIRPIN = hikeLine([0, 0], [1, 0], [1, 0.03], [0, 0.03], [0, 0.06], [1, 0.06]); // 3 legs 30 m apart
test('a hike: what is left on a loop, there and back, and between hairpins', () => {
  const run = (line: HP.Line, ...kms: [number, number, number?][]) => hikeSays(hikeWalk(line, kms).last);
  eq(
    [run(LOOP, [0, 0]), run(LOOP, [0, 3]), run(LOOP, [0, 8]), run(LOOP, [8, 7]), run(LOOP, [5, 6]), run(LOOP, [6, 5])],
    [
      '8.0 left, to the end',
      '5.0 left, to the end',
      '0.0 left, to the end, there',
      '7.0 left, to the start',
      '2.0 left, to the end',
      '5.0 left, to the start',
    ],
  );
  eq(
    [
      run(BACK, [0, 0]),
      run(BACK, [0, 3]),
      run(BACK, [0, 5]),
      run(BACK, [0, 8]),
      run(BACK, [2, 2]),
      run(BACK, [2, 2.2]),
      run(BACK, [6, 6.2]),
    ],
    [
      '8.0 left, to the end',
      '5.0 left, to the end',
      '3.0 left, to the end',
      '0.0 left, to the end, there',
      'unsure',
      '5.8 left, to the end',
      '1.8 left, to the end',
    ],
  );
  // At the far end of the trail, then back the way you came.
  const { seen: back } = hikeWalk(LOOP, [
      [4, 8],
      [8, 8],
      [8, 7.8],
    ]),
    there = back.findIndex((p) => p?.arrived);
  assert(
    there > 0 &&
      back.slice(there).every((p) => !p || p.arrived || p.dir < 0 || p.left < 0.15) &&
      hikeSays(back.at(-1)) === '7.8 left, to the start',
  );
  // Halfway, both ways have the same way left, but not the same climb: not said before you move.
  eq(
    [run(LOOP, [4, 4]), run(LOOP, [4, 4.2]), run(LOOP, [4, 3.8])],
    ['unsure', '3.8 left, to the end', '3.8 left, to the start'],
  );
  // Turned round before the far end: what is left is the way back, not the way on.
  eq(
    [run(BACK, [0, 3], [3, 2]), run(HAIRPIN, [0, 1.56]), run(HAIRPIN, [0, 2.56])],
    ['2.0 left, to the start', '1.5 left, to the end', '0.5 left, to the end'],
  );
  // Never a wrong number on the way.
  for (const [line, to] of [
    [LOOP, 8],
    [BACK, 8],
    [HAIRPIN, 3.06],
    [ZIGZAG, 1.66],
  ] as const) {
    const { seen } = hikeWalk(line, [[0, to]]);
    const off = seen.filter(
      (p, k) => p && Math.abs(line.cum.at(-1)! - (to * k) / (seen.length - 1) - p.left) > 0.12,
    ).length;
    assert(
      !off && seen.filter(Boolean).length > seen.length * 0.9,
      `${off} wrong, ${seen.filter(Boolean).length} of ${seen.length} shown`,
    );
  }
});
test('a hike: the phone back out of the pocket, breaks, and off the trail', () => {
  // Away for 45 min: 3 km on, past the far end; or for 5 min only: 300 m on, still before it.
  eq(
    [
      [1, 4, 2700],
      [2.8, 5.8, 2700],
      [3.4, 3.7, 270],
    ].map(([a, b, s]) =>
      hikeSays(
        hikeWalk(BACK, [
          [0, a],
          [b, b, s],
        ]).last,
      ),
    ),
    ['4.0 left, to the end', '2.2 left, to the end', '4.3 left, to the end'],
  );
  // Ten minutes later at a place passed both ways: 100 m on after a rest, or already on the way back? Not said until you walk on.
  eq(
    [
      hikeWalk(BACK, [
        [0, 3.5],
        [3.6, 3.6, 600],
      ]),
      hikeWalk(BACK, [
        [0, 3.5],
        [3.6, 3.8, 600],
      ]),
      hikeWalk(BACK, [
        [0, 3.5],
        [4.4, 4.6, 600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', '4.2 left, to the end', '3.4 left, to the end'],
  );
  // With a steady GPS: an hour later at the very place it was last seen at, on the way back by now? But a rest seen all along is no time to have walked in.
  const still = (walk: HP.Walk, s: number) => HP.follow(BACK, walk, { ll: walk.at.ll, acc: 10, t: walk.t + s * 1000 })!;
  const { walk: hutUp } = hikeWalk(BACK, [[0, 3.5]]),
    rested = Array.from({ length: 60 }).reduce<HP.Walk>((w) => still(w, 10), hutUp);
  eq(
    [hikeSays(HP.progressOf(BACK, still(hutUp, 3600))), hikeSays(HP.progressOf(BACK, rested))],
    ['unsure', '4.5 left, to the end'],
  );
  assert(hikeWalk(BACK, [[3.5, 3.7]], rested).seen.every((p) => p && p.left > 4.2));
  // An hour on a bench by the trail changes nothing.
  const bench = hikeWalk(LOOP, [[0, 3], ...Array.from({ length: 180 }, (): [number, number] => [3, 3])]);
  assert(bench.seen.slice(-300).every((p) => p && Math.abs(p.left - 5) < 0.05 && p.dir > 0));
  const { walk } = hikeWalk(LOOP, [[0, 3]]),
    at = (km: number, side: number) => offset(pointAtKm(LOOP.pts, LOOP.cum, km), side, 0);
  const hut = HP.follow(LOOP, walk, { ll: at(3, 200), acc: 10, t: walk.t + 300_000 })!;
  assert(Math.abs(hut.off! - 200) < 15 && hikeSays(HP.progressOf(LOOP, hut)) === '5.0 left, to the end');
  eq(
    [hikeSays(hikeWalk(LOOP, [[3.1, 3.2, 1800]], hut).last), hikeWalk(LOOP, [[3.1, 3.2, 1800]], hut).walk.off],
    ['4.8 left, to the end', undefined],
  );
  // Out of the pocket beside the trail: not where it was last seen.
  const seenOff = HP.follow(LOOP, walk, { ll: at(3, 200), acc: 10, t: walk.t + 30_000 })!,
    later = HP.follow(LOOP, seenOff, { ll: at(3.2, 200), acc: 10, t: walk.t + 900_000 })!;
  eq(
    [hut, seenOff, later].map((w) => w.unseen > 0),
    [true, false, true],
  );
  // A quarter of an hour beside the trail, seen all along, then back on it 90 m earlier: not on the way back.
  const beside = Array.from({ length: 90 }).reduce<HP.Walk>(
    (w) => HP.follow(BACK, w, { ll: offset(hutUp.at.ll, 0, 70), acc: 10, t: w.seen + 10_000 })!,
    hutUp,
  );
  const again = hikeWalk(BACK, [[3.41, 3.6]], beside);
  assert(
    beside.off! > 60 &&
      again.walk.off == null &&
      hikeSays(again.last) === '4.4 left, to the end' &&
      again.seen.every((p) => !p || p.left > 4.2),
  );
  // Opened at a loop's start, then in the pocket: walked the other way, or fast the signed way? Not said until you walk on.
  eq(
    [
      hikeWalk(LOOP, [
        [0, 0],
        [5, 5, 3600],
      ]),
      hikeWalk(LOOP, [
        [0, 0],
        [5, 4.8, 3600],
      ]),
      hikeWalk(LOOP, [
        [0, 0],
        [3, 3.2, 3600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', '4.8 left, to the start', '4.8 left, to the end'],
  );
  // ... also where the loop ends 20 m from its start, or is a small one at the far end.
  const open = hikeLine([0, 0], [2, 0], [2, 2], [0, 2], [0, 0.02]),
    summit = hikeLine([0, 0], [4, 0], [4.3, 0.3], [4.6, 0], [4.3, -0.3], [4, 0], [0, 0]);
  eq(
    [
      hikeWalk(open, [
        [0, 0],
        [5, 5, 3600],
      ]),
      hikeWalk(summit, [
        [0, 0],
        [5, 5, 3600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', 'unsure'],
  );
  // ... or 70 m from it; there, going on to the start (or, the other way round, to the end) is not setting off again.
  const wide = hikeLine([0, 0], [2, 0], [2, 2], [0, 2], [0, 0.07]),
    whole = wide.cum.at(-1)!;
  eq(
    [
      hikeWalk(wide, [
        [0, 0],
        [5, 5, 3600],
      ]),
      hikeWalk(wide, [
        [0, 0],
        [5, 4.8, 3600],
      ]),
    ].map((r) => hikeSays(r.last)),
    ['unsure', '4.8 left, to the start'],
  );
  for (const [from, to, y] of [
    [whole - 1, whole, [70, 0]],
    [1, 0, [0, 70]],
  ] as const) {
    let { walk: w } = hikeWalk(wide, [[from, to]]);
    for (let i = 0; i <= 12; i++)
      w = HP.follow(wide, w, {
        ll: offset([8, 47], 0, y[0] + (y[1] - y[0]) * Math.min(1, i / 7)),
        acc: 10,
        t: w.seen + 10_000,
      })!;
    assert(HP.progressOf(wide, w)?.arrived, hikeSays(HP.progressOf(wide, w)));
  }
  // Too coarse to use, or never on the trail: nothing.
  eq(
    [
      HP.follow(LOOP, walk, { ll: at(5, 0), acc: 200, t: walk.t + 10_000 }) === walk,
      HP.follow(LOOP, null, { ll: at(3, 900), acc: 5, t: 1 }),
    ],
    [true, null],
  );
});
test('a hike: its heights are where they were measured', () => {
  // 1 km straight in 2 points, then 1 km of bends in 598 that the thinned line cuts short.
  const pts: HK.HikePoint[] = [
    [8, 47],
    ...Array.from(
      { length: 598 },
      (_, i): HK.HikePoint => [...offset([8, 47], i % 2 ? 1.5 : 0, 1000 + i * 0.7), 500 + i] as HK.HikePoint,
    ),
  ];
  const kms = HK.profileKms(pts, [0, 500, 1000, 1000 + 597 * 0.7]),
    whole = HK.hikeKm(pts),
    own = HK.ownKms(pts);
  assert(
    Math.abs(kms[1] - 0.5) < 0.02 && Math.abs(kms[2] - 1) < 0.02 && Math.abs(kms[3] - whole) < 1e-9 && whole > 1.9,
    `${kms} of ${whole}`,
  );
  assert(
    own.length === HK.ownHeights(pts).length && Math.abs(own[0] - 1) < 0.01 && Math.abs(own.at(-1)! - whole) < 1e-9,
  );
});
test('a hike: the heights ahead, either way', () => {
  const hs = [500, 700, 600, 900],
    kms = [0, 1, 3, 4];
  const say = (km: number, dir: 1 | -1) => HP.heightsAhead(hs, kms, { km, dir });
  eq(
    [say(0, 1), say(2, 1), say(2, -1), say(4, 1), say(4, -1), HK.climb(say(2, 1))],
    [[500, 700, 600, 900], [650, 600, 900], [650, 700, 500], [900], [900, 600, 700, 500], { up: 300, down: 50 }],
  );
});

const python = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
if (spawnSync(python, ['-c', 'import osmium'], { stdio: 'ignore' }).status === 0) {
  group('Python build_mtb.py & build_ski.py');
  const toolsDir = fileURLToPath(new URL('../../../tools/', import.meta.url));
  const runPy = <T,>(prefix: string, script: string): T => {
    const dir = fs.mkdtempSync(join(tmpdir(), prefix));
    try {
      fs.writeFileSync(join(dir, 't.py'), script);
      return JSON.parse(
        execFileSync(python, [join(dir, 't.py'), join(dir, 't.osm.pbf'), toolsDir], { encoding: 'utf8' }),
      ) as T;
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  };
  test('build_mtb.py synthetic PBF extract', () => {
    type Feat = { n?: string; k?: string; r?: string; d?: number; o?: 1; u?: 1; s?: number; j?: 1; c: number[][] };
    const [out, split] = runPy<[[string, { n: string; lifts: Feat[]; trails: Feat[]; places: Feat[] }][], string[]]>(
      'mtb-build-',
      `
import json, sys, osmium
sys.path.insert(0, sys.argv[2])
import build_mtb
D, G, F, P, T, Y, N = dict, 'gondola', 'funicular', 'path', 'track', 'yes', 'no'
nodes, ways, rels, pois = {}, [], [], []
nid = lambda p: nodes.setdefault(p, len(nodes) + 1)
def way(pts, **tags):
    ways.append((len(ways) + 100, [nid(p) for p in pts], {k.replace('_', ':'): v for k, v in tags.items()}))
    return ways[-1][0]
v = lambda x, a=46.0, b=46.01: [(x, a), (x, b)]
gy = lambda n, **k: D(aerialway=G, name=n, bicycle=Y, **k)
for pts, t in [
    (v(8.0, 46.02, 46.0), D(aerialway=G, name='G')), (v(8.005), D(aerialway='chair_lift', name='Ch')),
    (v(8.006), D(aerialway='chair_lift', name='Cy', aerialway_bicycle='summer')), (v(8.008), D(aerialway=G, name='Gn', bicycle=N)),
    (v(8.01, 46.0, 46.005), D(railway=F, name='Fu')), (v(8.009), D(aerialway='cable_car', name='Farm', aerialway_occupancy='4')),
    (v(8.011), D(aerialway='t-bar', name='Tb', bicycle=Y)), (v(8.03), gy('Far2')), (v(9.002, 46.0, 46.02), D(aerialway=G, name='Bikelift')),
    ([(7.99, 45.995), (8.04, 45.995), (8.04, 46.025), (7.99, 46.025), (7.99, 45.995)], D(landuse='winter_sports', name='Ski G')),
    (v(9.004, 46.012, 46.02), D(aerialway=G, name='Flatlift')), (v(9.02, 46.0, 46.005), D(aerialway=G, name='Townlift')),
    (v(9.01, 46.0, 46.003), D(railway=F, name='Schrägaufzug X', bicycle=Y)), ([(8.033, 46.008), (8.0303, 46.0103), (8.0345, 46.0145), (8.037, 46.018)], D(highway=T, name='Link')),
    (v(8.0345, 46.0145, 46.024), D(highway=P, name='T2', mtb_scale='1')), (v(8.031, 46.0, 46.005), gy('Slow', aerialway_duration='35')),
    ([(8.024, 46.019), (8.025, 46.019), (8.026, 46.019), (8.026, 46.021), (8.024, 46.021), (8.024, 46.019)], D(highway=P, name='Ring', mtb_scale='1')),
    (v(8.031, 46.005, 46.01), gy('Slow', aerialway_duration='40')), ([(8.024, 46.0), (8.024, 46.005), (8.024, 46.01)], gy('Neg', aerialway_duration='-5')),
    ([(8.0, 46.0), (8.0, 46.01), (8.00001, 46.02), (8.0, 46.03)], D(highway=P, name='Flow', mtb_scale='1;2')),
    ([(8.0, 46.01), (8.003, 46.012)], D(highway=P, name='Bikes ok', bicycle=Y)), ([(8.0, 46.03), (8.03, 46.03)], D(highway='residential', name='Dead end')),
    ([(8.0, 46.01), (8.0105, 46.0055)], D(highway=T, name='To lift')), (v(9.0), gy('Solo')), (v(10.0), gy('Tiny')),
]: way(pts, **t)
for a, b in ((46.0, 46.003), (46.003, 46.006), (46.006, 46.009)): way(v(8.02, a, b), railway=F, name='Fn', bicycle=Y, aerialway_duration='3')
for x, n, split_br, rev in [(8.022, 'Lp', False, False), (8.023, 'Lq', True, False), (8.021, 'Lr', True, True)]:
    ft = D(railway=F, name=n, bicycle=Y)
    for a, b in ((46.0, 46.003), (46.004, 46.008)): way(v(x, a, b), **ft)
    for dx, r in ((0.0002, rev), (-0.0002, False)):
        if split_br:
            way([(x, 46.003), (x + dx, 46.0035)], **ft)
            way([(x, 46.004), (x + dx, 46.0035)] if r else [(x + dx, 46.0035), (x, 46.004)], **ft)
        else: way([(x, 46.003), (x + dx, 46.0035), (x, 46.004)], **ft)
p1, t1 = (lambda **kw: D(highway=P, mtb_scale='1', **kw)), (lambda **kw: D(highway=T, mtb_scale='1', **kw))
for x, n, t, *ys in [
    (8.0125, 'Vehicle no', t1(vehicle=N)), (8.0135, 'Sidepath', p1(bicycle='use_sidepath')), (8.0145, 'Access no', p1(access=N, bicycle=Y)),
    (8.0155, 'Fwd no', p1(bicycle_forward=N)), (8.0165, 'Round', p1(junction='roundabout')), (8.0175, 'Both', D(highway=P, mtb_type='downhill', oneway=N, mtb_scale='2')),
    (8.0185, 'Bike both', p1(oneway=Y, oneway_bicycle=N)), (8.039, 'Fwd yes', t1(bicycle=N, bicycle_forward=Y), 46.0, 46.008),
    (8.0393, 'Veh back', p1(vehicle_backward='private'), 46.0, 46.008), (8.0396, 'Bike veh', p1(bicycle=Y, vehicle_backward='private'), 46.0, 46.008),
    (8.036, 'Fwd sidepath', p1(bicycle_forward='use_sidepath'), 46.0, 46.008), (8.037, 'Back private', p1(bicycle_backward='private'), 46.0, 46.008),
    (8.038, 'Oneway fwd no', p1(oneway=Y, bicycle_forward=N), 46.0, 46.008), (8.0236, 'Pass', p1(), 46.009, 46.011),
    (8.025, 'Agri', t1(access='agricultural;forestry')), (8.026, 'Delivery', t1(vehicle='delivery')), (8.027, 'Both no', p1(bicycle_forward=N, bicycle_backward='dismount')),
    (8.001, 'Steep', D(highway=P, mtb_scale='6'), 46.0, 46.001), (8.002, 'Hike', D(highway=P)), (8.0035, 'No bikes', t1(bicycle=N)),
    (8.003, 'One way', D(highway=P, bicycle='designated', oneway='-1'), 46.01, 46.0), (8.004, 'Down', D(highway=P, mtb_scale='3', mtb_type='downhill'), 46.005, 46.015),
    (8.0, 'Edge', p1(), 46.03, 46.036), (8.002, 'Abroad', p1(), 46.036, 46.037), (9.0, 'Far', D(highway=P, mtb_scale='2'), 46.0, 46.032),
    (10.0, 'Short', D(highway=P, mtb_scale='2'), 46.0, 46.009),
]: way(v(x, *(ys or (46.0, 46.01))), name=n, **t)
r1, r2, r3 = [way(v(x), highway=P, name=n) for x, n in ((8.007, 'Routed'), (8.028, 'Named route'), (8.029, 'Plain route'))]
rels += [(400, [r1], D(route='mtb', ref='644')), (401, [r1], D(route='mtb', ref='1')), (402, [r2], D(route='mtb', name='Panorama')), (403, [r3], D(route='mtb'))]
pois += [((8.0245, 46.005), D(amenity='restaurant', name='Mid lift')), ((8.0, 45.999), D(place='village', name='Low')), ((8.0, 46.021), D(place='village', name='High')),
    ((8.0003, 46.0302), D(amenity='cafe', name='Top')), ((8.0002, 46.0101), D(amenity='bicycle_repair_station')), ((8.0004, 46.0201), D(tourism='alpine_hut', name='Hut')),
    ((8.0, 46.0), D(amenity='restaurant')), ((8.0, 45.98), D(shop='bicycle', name='Bikes')), ((8.02, 46.006), D(railway='station', name='Mid'))]
w = osmium.SimpleWriter(sys.argv[1])
for p, i in nodes.items(): w.add_node(osmium.osm.mutable.Node(id=i, location=p))
for i, (p, tags) in enumerate(pois): w.add_node(osmium.osm.mutable.Node(id=1000 + i, location=p, tags=tags))
for i, n, tags in ways: w.add_way(osmium.osm.mutable.Way(id=i, nodes=n, tags=tags))
for i, m, tags in rels: w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in m], tags=tags))
w.close()
r, at = build_mtb.read([sys.argv[1]]), lambda p: None if p[1] > 46.035 else 1000 + (p[1] - 46) * 10000
built = build_mtb.finish(build_mtb.group(build_mtb.bike_lifts(r, at), r.ways, r.resorts), at, r.places, r.towns, r.resorts)
big = [('Big', [7.0, 46.0, 7.2, 46.2], [[(7.0, 46.0), (7.2, 46.0), (7.2, 46.2), (7.0, 46.2), (7.0, 46.0)]])]
towns = [('Main', (7.05, 46.04)), ('Side', (7.15, 46.04)), ('Out', (7.21, 46.04))]
part = lambda x, n, m: {'lifts': [{'n': n, 'k': G, 'c': v(x, 46.05, 46.05 + m)}], 'ways': []}
split = build_mtb.finish([part(7.05, 'LA', .1), part(7.15, 'LB', .01), part(7.19, 'LC', .01), part(7.3, 'LD', .01)], lambda p: 1000, [], towns, big)
assert build_mtb.dp([(8, 46), (8, 46), (8, 46)], 2) == [(8, 46), (8, 46)]
g = lambda n, *c: {'n': n, 'k': F, 'c': list(c)}
j1, _ = build_mtb.join_lifts([g('Li', (8, 46), (8, 46.003)), g('Li', (8, 46.003), (8, 46.004), (8, 46.008)), g('Li', (8, 46.003), (8.0002, 46.0035), (8, 46.004))], lambda p: False)
j2, _ = build_mtb.join_lifts([D(g('East', (8, 46), (8, 46.001)), k=G), D(g('', (8, 46.002), (8, 46.001)), k=G), D(g('West', (8, 46.002), (8, 46.003)), k=G)], lambda p: False)
assert [l['c'] for l in j1] == [[(8, 46), (8, 46.003), (8, 46.004), (8, 46.008)]] and sorted(l['n'] for l in j2) == ['East', 'West']
for tags, want in [({'highway': P, 'oneway:bicycle': N, 'vehicle:backward': N}, 0), ({'oneway:bicycle': N, 'bicycle:backward': N}, 1),
    ({'oneway:bicycle': N, 'access:forward': 'private', 'access:backward': 'forestry'}, None), ({'oneway:bicycle': N, 'vehicle': N, 'vehicle:forward': Y}, 1)]:
    assert build_mtb.direction(tags) == want
print(json.dumps([built, [a['n'] for _, a in split]]))
`,
    );
    const a = out[1][1],
      tr = (n: string) => a.trails.find((t) => t.n === n)!,
      bare = ({ c: _, ...g }: Feat) => g;
    eq(
      [
        out.map(([id, x]) => [id, x.n]),
        out[0][1].lifts.map((l) => l.n).sort(),
        split.sort(),
        a.lifts
          .filter((l) => !['Fn', 'Lp', 'Lq', 'Lr'].includes(l.n!))
          .map(bare)
          .sort((x, y) => x.n!.localeCompare(y.n!)),
        a.lifts.filter((l) => l.n === 'Fn').map((l) => [l.c, l.s, l.j]),
        a.lifts.find((l) => l.n === 'G')!.c,
        a.trails.map((t) => t.n).sort(),
        [tr('Named route').r, tr('Plain route').r],
        a.lifts.filter((l) => l.n === 'Lp').map((l) => l.c.length),
        a.lifts.filter((l) => l.n === 'Lq').map((l) => l.c.length),
        a.lifts.filter((l) => l.n === 'Lr').map((l) => [l.c[0], l.c.length]),
        tr('Pass').c,
        tr('Link').c,
        tr('Ring').c.map((p) => p.slice(0, 2)),
        ['Fwd no', 'Round', 'Both', 'Bike both', 'Fwd sidepath', 'Back private', 'Fwd yes', 'Veh back', 'Bike veh'].map(
          (n) => [tr(n).o, tr(n).c[0][1]],
        ),
        bare(tr('Flow')),
        tr('Flow').c,
        tr('Steep').d,
        bare(tr('Routed')),
        bare(tr('Bikes ok')),
        [tr('One way').o, tr('One way').c[0]],
        [tr('Down').o, tr('Down').c[0]],
        tr('Edge').c,
        a.places.map((p) => `${p.n} ${p.k}`).sort(),
      ],
      [
        [
          ['low', 'Low'],
          ['ski-g', 'Ski G'],
        ],
        ['Bikelift', 'Solo'],
        ['Big', 'Out', 'Out · LC', 'Side'],
        [
          { n: 'Cy', k: 'chair_lift' },
          { n: 'Far2', k: 'gondola' },
          { n: 'Fu', k: 'funicular', u: 1 },
          { n: 'G', k: 'gondola', u: 1 },
          { n: 'Neg', k: 'gondola' },
          { n: 'Slow', k: 'gondola' },
        ],
        [
          [
            [
              [8.02, 46],
              [8.02, 46.003],
              [8.02, 46.006],
            ],
            120,
            undefined,
          ],
          [
            [
              [8.02, 46.006],
              [8.02, 46.009],
            ],
            60,
            1,
          ],
        ],
        [
          [8, 46],
          [8, 46.02],
        ],
        [
          'Access no',
          'Back private',
          'Bike both',
          'Bike veh',
          'Bikes ok',
          'Both',
          'Down',
          'Edge',
          'Flow',
          'Fwd no',
          'Fwd sidepath',
          'Fwd yes',
          'Link',
          'Named route',
          'One way',
          'Pass',
          'Plain route',
          'Ring',
          'Round',
          'Routed',
          'Steep',
          'T2',
          'To lift',
          'Veh back',
        ],
        ['Panorama', 'MTB'],
        [5],
        [5],
        [[[8.021, 46], 5]],
        [
          [8.0236, 46.009, 1090],
          [8.0236, 46.01, 1100],
          [8.0236, 46.011, 1110],
        ],
        [
          [8.0303, 46.0103, 1103],
          [8.0345, 46.0145, 1145],
        ],
        [
          [8.024, 46.019],
          [8.026, 46.019],
          [8.026, 46.021],
          [8.024, 46.021],
          [8.024, 46.019],
        ],
        [
          [1, 46.01],
          [1, 46],
          [undefined, 46],
          [undefined, 46],
          [1, 46.008],
          [1, 46],
          [1, 46],
          [1, 46],
          [undefined, 46],
        ],
        { n: 'Flow', d: 2, k: 'path' },
        [
          [8, 46, 1000],
          [8, 46.01, 1100],
          [8, 46.02, 1200],
          [8, 46.03, 1300],
        ],
        5,
        { n: 'Routed', r: '1', k: 'path' },
        { n: 'Bikes ok', k: 'path' },
        [1, [8.003, 46, 1000]],
        [1, [8.004, 46.015, 1150]],
        [
          [8, 46.03, 1300],
          [8, 46.036, 1300],
        ],
        ['Hut alpine_hut', 'Repair station bicycle_repair_station', 'Top cafe'],
      ],
    );
  });
  test('build_ski.py synthetic PBF extract', () => {
    type Feat = { n?: string; k?: string; r?: string; d?: string; s?: number; j?: 1; c: number[][] };
    const out = runPy<{ lifts: Feat[]; pistes: Feat[]; places: Feat[] }>(
      'ski-build-',
      `
import json, sys, osmium
sys.path.insert(0, sys.argv[2])
import build_ski
D, TB, G, DH, R = dict, 't-bar', 'gondola', 'downhill', 'restaurant'
w = osmium.SimpleWriter(sys.argv[1])
node = lambda i, lon, lat, **tags: w.add_node(osmium.osm.mutable.Node(id=i, location=(lon, lat), tags=tags))
way = lambda i, nodes, **tags: w.add_way(osmium.osm.mutable.Way(id=i, nodes=nodes, tags={k.replace('_', ':'): v for k, v in tags.items()}))
rel = lambda i, ways, **tags: w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in ways], tags={k.replace('_', ':'): v for k, v in tags.items()}))
aw = lambda k, n, d=None: D(aerialway=k, name=n, **({'aerialway_duration': d} if d else {}))
dh = lambda **k: D(piste_type=DH, **k)
for i, lon, lat in [(1, 8, 46), (2, 8, 46.0034), (3, 8, 46.00346), (4, 8, 46.0081), (10, 8.01, 46), (11, 8.01, 46.01), (12, 8.01, 46.01004), (20, 8.02, 46),
    (21, 8.02, 46.011), (22, 8.02, 46.027), (30, 8.03, 46), (31, 8.03, 46.005), (32, 8.03, 46.01), (40, 8.04, 46), (41, 8.04, 46.005), (45, 8.025, 46),
    (46, 8.025, 46.01), (47, 8.025, 46.0102), (48, 8.025, 46.02), (42, 8.045, 46), (43, 8.045, 46.0045), (44, 8.045, 46.00425), (50, 8.05, 46.01), (51, 8.05, 46),
    (52, 8.06, 46.01), (53, 8.06, 46), (54, 8.065, 46.01), (55, 8.065, 46), (56, 8.068, 46.01), (57, 8.068, 46), (58, 8.069, 46.01), (59, 8.069, 46),
    (61, 8.0695, 46), (62, 8.0705, 46), (63, 8.0705, 46.001), (64, 8.0695, 46.001)]: node(i, lon, lat)
for i, lon, lat, a in [(60, 8.07, 46.0005, R), (65, 8.07, 46.0005, 'cafe'), (66, 8.09, 46, R)]: node(i, lon, lat, amenity=a, name='Hut')
for i, ns, t in [(100, [1, 2], aw(TB, 'Zw', '5:40')), (101, [2, 3], aw(TB, 'Zw', '5:40')), (102, [3, 4], aw(TB, 'Zw', '5:40')), (110, [10, 11], aw('drag_lift', 'Bf')),
    (111, [11, 12], aw('drag_lift', 'Bf')), (120, [20, 21], aw(G, 'Ku', '4.7')), (121, [21, 22], aw(G, 'Ku', '6.1')), (125, [45, 46], aw(G, 'Mn', '5')),
    (126, [46, 47], aw(G, 'Mn')), (127, [47, 48], aw(G, 'Mn', '6')), (130, [30, 31], aw('platter', 'Ma')), (131, [32, 31], aw('platter', 'Ma')),
    (140, [40, 41], aw(TB, 'Tb', '5')), (141, [41, 40], aw(TB, 'Tb', '5')), (142, [42, 43], aw(TB, 'Rv')), (143, [43, 44], aw(TB, 'Rv')),
    (300, [50, 51], dh(name='Couloir', piste_difficulty='extreme')), (301, [52, 53], dh()), (302, [54, 55], dh(name='Own', piste_difficulty='advanced')),
    (303, [56, 57], dh()), (304, [58, 59], dh()), (310, [61, 62, 63, 64, 61], D(amenity=R, name='Hut', building='yes'))]: way(i, ns, **t)
for i, ws, kw in [(400, [301, 302, 303], D(piste_type=DH, name='Rel', piste_ref='7', piste_difficulty='easy')),
    (401, [303], D(piste_type=DH, name='Other')), (402, [304], D(piste_type='nordic', name='Loipe'))]: rel(i, ws, route='piste', **kw)
w.close()
r = build_ski.read([sys.argv[1]])
build_ski.chain_lifts(r.lifts)
print(json.dumps({'lifts': r.lifts, 'pistes': r.pistes, 'places': r.places}))
`,
    );
    const pcs = (n: string) => out.lifts.filter((l) => l.n === n).map((l) => [l.s, l.j]);
    const pi = (lon: number) => (({ c: _, ...p }: Feat) => p)(out.pistes.find((q) => q.c[0][0] === lon)!);
    eq(
      [
        ['Zw', 'Bf', 'Ku', 'Mn', 'Ma', 'Tb', 'Rv'].map(pcs),
        [8.05, 8.06, 8.065, 8.068, 8.069].map(pi),
        out.places.map((p) => `${p.n} ${p.k} ${p.c}`),
      ],
      [
        [
          [
            [143, undefined],
            [3, 1],
            [195, 1],
          ],
          [
            [undefined, undefined],
            [undefined, 1],
          ],
          [
            [282, undefined],
            [366, undefined],
          ],
          [
            [300, undefined],
            [undefined, 1],
            [360, undefined],
          ],
          [
            [undefined, undefined],
            [undefined, undefined],
          ],
          [
            [300, undefined],
            [300, undefined],
          ],
          [
            [undefined, undefined],
            [undefined, undefined],
          ],
        ],
        [{ n: 'Couloir', d: 'freeride' }, { n: 'Rel', r: '7', d: 'easy' }, { n: 'Own', r: '7', d: 'advanced' }, {}, {}],
        ['Hut cafe 8.07,46.0005', 'Hut restaurant 8.09,46', 'Hut restaurant 8.0699,46.0004'],
      ],
    );
  });
}
finish('extensions');
