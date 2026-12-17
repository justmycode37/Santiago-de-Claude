// Extension host, slots, start-time, MTB, Ski, Ski busyness, Hiking, and Python build_mtb/build_ski tests.
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  areasAt as mtbAreasAt, bikeStations, mtbRoute, mtbRouteOptions, nearestOn, segmentSeconds, profile, distM,
  DEFAULT_PREFS as MTB_PREFS, PRESETS, REACH_M, JOIN_M,
  type MtbArea, type LngLat as ExtLL, type Trail, type Prefs as MtbPrefs, type Difficulty,
} from '../src/extensions/mtb/route.ts';
import { bikeReservation, bikesOk, loadedThere, pickArea, startOn, triedIn } from '../src/extensions/mtb/plan.ts';
import { Bikes } from '../src/kante-api.ts';
import {
  trackFix as mtbTrackFix, addStretch as mtbAdd, tally as mtbTally, measuredKmh as mtbKmh, measuredClimb,
  sanitize as mtbSanitize, migrateHistory, readHistory, hold, writeHistory, deleteHistory, MAX_DAYS,
  type History as MtbHistory, type Kind as MtbKind, type Kept, type Tracker as MtbTracker, type Stretch,
} from '../src/extensions/mtb/track.ts';
import {
  areasAt as skiAreasAt, skiRoute, skiRouteOptions, skiStations, skiTimes, downAt, valleyStop,
  DEFAULT_PREFS as SKI_PREFS, REACH_M as SKI_REACH, JOIN_M as SKI_JOIN, type Lift, type SkiArea,
} from '../src/extensions/ski/route.ts';
import {
  trackFix as skiTrackFix, addStretch as skiAdd, tally as skiTally, measuredKmh as skiKmh, sanitize as skiSanitize,
  type History as SkiHistory, type Tracker as SkiTracker,
} from '../src/extensions/ski/track.ts';
import { mapPixel, onMap, pickMap, type AreaMaps, type PisteMap } from '../src/extensions/ski/pistemap.ts';
import {
  matchLifts, resortsFor, estimateWait, isFresh, keepUntil, RADAR_TTL, RETRY_MS, type RadarLift, type RadarResort,
} from '../src/extensions/ski/busy.ts';
import {
  climb, decodeGpx, formatDuration, hikeKm, hikeMinutes, joinParts, ownHeights,
  parseGpx, routeSign, splitTitle, thin, thinHike, toLv95, type HikePoint,
} from '../src/extensions/hiking/hikes.ts';
import { fromSwiss, nextDay, swissParts } from '../src/swiss-time.ts';
import type { Fix } from '../src/gps-filter.ts';
import { assert, eq, finish, group, loadMod, memStorage, settle, test, testAsync, tick } from './test-util.mts';

const relNear = (x: number, want: number, share = 0.03) => Math.abs(x / want - 1) <= share;
const dLat = 1 / 111_195, lonM = dLat / Math.cos((46 * Math.PI) / 180);
const keys = (d: Record<string, unknown>) => Object.keys(d).join();
const mkRnd = (seed = 7919) => () => (seed = (seed * 16807) % 2147483647) / 2147483647;
const kindsOf = (r: { legs: { kind: string; name?: string }[] } | null | undefined) =>
  (r ? r.legs.filter((l) => l.kind !== 'walk').map((l) => l.kind + ':' + l.name).join(' ') : 'none');
const mkFixes = (from: ExtLL, to: ExtLL, ms: number,
  o: { side?: number; jitter?: number; acc?: number; speed?: number; simulated?: boolean } = {}): Fix[] => {
  const n = Math.floor(distM(from, to) / ms);
  return Array.from({ length: n + 1 }, (_, i) => ({
    ll: [from[0] + ((to[0] - from[0]) * i) / n + (i % 2 ? 1 : -1) * (o.side || 0) * lonM,
      from[1] + ((to[1] - from[1]) * i) / n + (i % 2 ? 1 : -1) * (o.jitter || 0) * dLat] as ExtLL,
    acc: o.acc ?? 5, t: 1e12 + i * 1000, speed: o.speed ?? null, simulated: o.simulated,
  }));
};
const runTrack = <A, H extends Record<string, unknown>, X>(
  trackFn: (st: { last: null }, a: A, f: Fix) => X | null, addFn: (h: H, d: string, x: X) => void, fs: Fix[], a: A,
): H => {
  const st = { last: null }, h = {} as H;
  for (const f of fs) {
    const x = trackFn(st, a, f);
    if (x) addFn(h, '2026-12-12', x);
  }
  return h;
};
const checkRealAreas = <A extends { b: [number, number, number, number]; lifts: { c: ExtLL[] }[]; places: { c: ExtLL }[] }>(
  dir: string, liftScore: (c: ExtLL[]) => number, routeFn: (d: A, a: ExtLL, b: ExtLL) => unknown,
  optsFn: (d: A, a: ExtLL, b: ExtLL) => { hardest: unknown; legs: { kind: string; m: number }[] }[], walkLim: number,
) => {
  const areas: { id: string; n: string }[] = JSON.parse(fs.readFileSync(`${dir}/areas.json`, 'utf8'));
  const all = new Map(areas.map((a) => [a.id, JSON.parse(fs.readFileSync(`${dir}/${a.id}.json`, 'utf8')) as A]));
  let routed = 0, asked = 0, ms = 0, longWalks = 0, twins = 0;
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
const { createHost, EXTENSIONS_KEY } = await loadMod('host.ts', EXT_URL);
const { useBackend } = await loadMod('../store.ts', EXT_URL);
const { SLOTS } = await loadMod('slots.ts', EXT_URL);
const savedOf = (s: { getItem(k: string): string | null }) => JSON.parse(s.getItem(EXTENSIONS_KEY.name) || 'null');
const chipsOf = (id: string) => SLOTS.list('search.categories').filter((c: { key?: string }) => c.key === id).length;
const rejects = (p: Promise<unknown>) => p.then(() => false, () => true);
const chip = (id: string) => ({ key: id, label: id, icon: { color: '', svg: '' } });
const silent = async <T,>(fn: () => T | Promise<T>): Promise<T> => {
  const ce = console.error;
  console.error = () => {};
  try { return await fn(); } finally { console.error = ce; }
};
const mkAddon = (id: string, extra: Record<string, unknown> = {}, activate?: (ctx: any) => void | Promise<void>) => {
  const log: string[] = [];
  let loads = 0;
  const mod = { activate: activate || ((ctx: any) => {
    log.push('activate');
    ctx.contribute('search.categories', chip(id));
    ctx.onDispose(() => log.push('dispose 1'));
    ctx.onDispose(() => log.push('dispose 2'));
  }) };
  return { manifest: { id, name: id, summary: '', description: '', version: '1', icon: { path: '', color: '' },
    load: () => (loads++, Promise.resolve(mod)), ...extra }, log, mod, loads: () => loads };
};
const mkHost = (catalog: unknown[], o: { storage?: unknown; existing?: boolean; kante?: { base: string; ok: boolean; features: string[] };
  webgl?: boolean; download?: () => Promise<void>; attach?: (...a: unknown[]) => Promise<() => void> } = {}) => {
  const kante = o.kante || { base: 'https://engine.test', ok: true, features: [] }, meta = new Set<() => void>();
  useBackend(o.storage || memStorage());
  const h = createHost({
    catalog, existingDevice: () => !!o.existing,
    kante: { get base() { return kante.base; }, ok: () => kante.ok, has: (f: string) => kante.features.includes(f) },
    onKanteMeta: (fn: () => void) => (meta.add(fn), () => meta.delete(fn)),
    device: { webgl: () => o.webgl !== false, camera: () => true, secureContext: () => true },
    downloadAssets: o.download || (() => Promise.resolve()), attachAssets: o.attach || (() => Promise.resolve(() => {})),
  });
  return { h, meta: () => meta.forEach((fn) => fn()), kante };
};
const startH = async (catalog: unknown[], o?: Parameters<typeof mkHost>[1]) => {
  const t = mkHost(catalog, o);
  return (await t.h.start(), t);
};

await testAsync(
  'host lifecycle: new/existing device, install/toggle/uninstall, failures, abort, requirements, Kante, tabs, private storage, assets',
  async () => {
    const a1 = mkAddon('n1'), st1 = memStorage(), { h: h1 } = await startH([a1.manifest], { storage: st1 });
    assert(!h1.get('n1')!.installed && h1.get('n1')!.status === 'available' && !a1.loads());
    eq(savedOf(st1), { v: 1, on: {} });
    assert(!(await startH([a1.manifest], { storage: st1, existing: true })).h.get('n1')!.installed);

    const { h: hu } = await startH([mkAddon('u1').manifest, mkAddon('u2').manifest], { existing: true });
    assert(hu.isOn('u1') && hu.isOn('u2') && chipsOf('u1') === 1 && chipsOf('u2') === 1);
    await Promise.all([hu.uninstall('u1'), hu.uninstall('u2')]);

    const g1 = mkAddon('g1'), stg = memStorage(), { h: hg } = await startH([g1.manifest], { storage: stg });
    let changes = 0;
    hg.onChange(() => changes++);
    await hg.install('g1');
    assert(hg.isOn('g1') && chipsOf('g1') === 1 && savedOf(stg).on.g1 === true && changes >= 2);
    await hg.setEnabled('g1', false);
    assert(!chipsOf('g1') && hg.get('g1')!.status === 'off' && g1.log.join() === 'activate,dispose 2,dispose 1' && savedOf(stg).on.g1 === false);
    await hg.setEnabled('g1', true).then(() => hg.setEnabled('g1', true));
    assert(chipsOf('g1') === 1);
    await hg.uninstall('g1');
    assert(!chipsOf('g1') && !hg.get('g1')!.installed && !('g1' in savedOf(stg).on));

    const { h: hd } = await startH([mkAddon('d1').manifest], { download: () => Promise.reject(new Error('offline')) });
    assert((await rejects(hd.install('d1'))) && !hd.get('d1')!.installed && hd.get('d1')!.status === 'available');

    let fail = true;
    const f1 = mkAddon('f1', {}, (ctx) => {
      ctx.contribute('search.categories', chip('f1'));
      if (fail) throw new Error('broken');
    });
    const stf = memStorage(), { h: hf } = await startH([f1.manifest], { storage: stf });
    await silent(() => hf.install('f1'));
    assert(hf.get('f1')!.status === 'failed' && hf.get('f1')!.note === 'broken' && !chipsOf('f1') && savedOf(stf).on.f1 === true);
    fail = false;
    await hf.retry('f1');
    assert(hf.isOn('f1') && chipsOf('f1') === 1);
    await hf.uninstall('f1');

    let release!: () => void, aborted = false;
    const gate = new Promise<void>((r) => { release = r; });
    const s1 = mkAddon('s1', {}, async (ctx) => {
      await gate;
      aborted = ctx.signal.aborted;
      ctx.contribute('search.categories', chip('s1'));
      ctx.onDispose(() => s1.log.push('late'));
    });
    const { h: hs } = await startH([s1.manifest]), inst = hs.install('s1');
    await settle();
    assert(hs.get('s1')!.status === 'starting');
    const off = hs.setEnabled('s1', false);
    release();
    await Promise.all([inst, off]);
    assert(aborted && !chipsOf('s1') && s1.log.includes('late') && hs.get('s1')!.status === 'off');
    await hs.uninstall('s1');

    const w1 = mkAddon('w1', { requires: { webgl: true } }), { h: hw } = await startH([w1.manifest], { webgl: false });
    assert(hw.get('w1')!.status === 'unsupported' && /3D/.test(hw.get('w1')!.note || '')
      && (await rejects(hw.install('w1'))) && !hw.get('w1')!.installed && !w1.loads());

    const k1 = mkAddon('k1', { kante: { needs: [{ feature: 'due', for: 'what is due' }], uses: [{ feature: 'formation', for: 'coaches' }] } });
    const { h: hoff } = await startH([k1.manifest], { existing: true, kante: { base: '', ok: false, features: [] } });
    assert(hoff.get('k1')!.status === 'blocked' && /switched off/.test(hoff.get('k1')!.note || '') && hoff.kanteState('formation') === 'off');
    const tk = await startH([k1.manifest], { existing: true, kante: { base: 'https://engine.test', ok: false, features: [] } });
    assert(tk.h.get('k1')!.status === 'waiting' && tk.h.kanteState('due') === 'unknown');
    await ([tk.kante.ok, tk.kante.features] = [true, ['formation']], tk.meta(), settle());
    assert(tk.h.get('k1')!.status === 'blocked' && /what is due/.test(tk.h.get('k1')!.note || ''));
    await (tk.kante.features = ['due', 'formation'], tk.meta(), settle());
    assert(tk.h.isOn('k1') && tk.h.kanteState('formation') === 'on');
    await tk.h.uninstall('k1');

    const tms = [mkAddon('t1').manifest, mkAddon('t2').manifest], stt = memStorage();
    const [{ h: tab1 }, { h: tab2 }] = await Promise.all([startH(tms, { storage: stt, existing: true }), startH(tms, { storage: stt, existing: true })]);
    await tab1.uninstall('t2').then(() => tab2.setEnabled('t1', false));
    assert(!('t2' in savedOf(stt).on) && savedOf(stt).on.t1 === false);
    await tab2.sync();
    assert(!tab2.get('t2')!.installed && tab2.get('t2')!.status === 'available');
    await tab1.uninstall('t1').then(() => tab2.sync());

    const q1 = mkAddon('q1', { kante: { needs: [{ feature: 'due', for: 'what is due' }] } });
    const tq = await startH([q1.manifest], { existing: true, kante: { base: 'https://engine.test', ok: false, features: [] } });
    const qoff = tq.h.setEnabled('q1', false);
    [tq.kante.ok, tq.kante.features] = [true, ['due']];
    tq.meta();
    await qoff.then(() => settle());
    assert(!tq.h.isOn('q1') && tq.h.get('q1')!.status === 'off');
    await tq.h.uninstall('q1');

    const no = () => { throw new Error('no'); };
    const { h: hp } = await startH([mkAddon('p1').manifest], { storage: { getItem: no, setItem: no, removeItem: no } });
    await hp.install('p1');
    assert(hp.isOn('p1'));
    await hp.uninstall('p1');

    const order: string[] = [];
    let attached = 0, failCode = true, loaded!: () => void;
    const ap = mkAddon('pa1', {
      load: () => (order.push('code'), failCode ? Promise.reject(new Error('no code')) : new Promise((r) => { loaded = () => r(ap.mod); })),
    });
    const { h: hap } = await startH([ap.manifest], {
      existing: true, attach: () => (order.push('assets'), attached++, Promise.resolve(() => { attached--; })),
    });
    assert(hap.get('pa1')!.status === 'failed' && hap.get('pa1')!.note === 'no code' && !attached);
    [failCode, order.length] = [false, 0];
    const on = hap.retry('pa1');
    await tick();
    eq(order, ['assets', 'code']);
    assert(!ap.log.length);
    await (loaded(), on);
    assert(hap.isOn('pa1') && attached === 1 && ap.log[0] === 'activate');
    await hap.uninstall('pa1');
    assert(!attached);
  },
);

await testAsync('links, SLOTS render/onChange/emit/forget, and start-time.ts', async () => {
  const hl = mkHost([mkAddon('l1', { links: ['#event/'] }).manifest]).h;
  let heard = 0;
  const stop = SLOTS.onChange('journey.actions', () => heard++);
  const rm1 = SLOTS.add('journey.actions', () => { throw new Error('bad'); }), rm2 = SLOTS.add('journey.actions', () => null);
  const out = await silent(() => SLOTS.render('journey.actions', (fn: () => unknown) => fn()));
  for (const fn of [rm1, rm1, rm2, stop]) fn();
  SLOTS.forget('journey.planned');
  const early: unknown[] = [], late: unknown[] = [], before: unknown[] = [], after: unknown[] = [];
  const c1 = SLOTS.add('journey.planned', (v: unknown) => early.push(v));
  SLOTS.emit('journey.planned', { req: 1 });
  SLOTS.emit('journey.planned', { req: 2 });
  const c2 = SLOTS.add('journey.planned', (v: unknown) => late.push(v));
  const late1 = late.length === 1 && (late[0] as { req: number }).req === 2 && early.length === 2;
  SLOTS.emit('journey.planned', { req: 3 });
  const c3 = SLOTS.add('journey.actions', () => (before.push(1), null));
  SLOTS.forget('journey.planned');
  const c4 = SLOTS.add('journey.planned', (v: unknown) => after.push(v));
  assert(hl.linkOwner('#event/abc')?.id === 'l1' && hl.linkOwner('#settings') === null && !out.length && heard === 4
    && late1 && early.length === 3 && late.length === 2 && !before.length && !after.length);
  for (const fn of [c1, c2, c3, c4]) fn();

  const { startWhen, askedFor, LATEST, IDLE_WAIT } = await loadMod('start-time.ts', EXT_URL);
  const page = (asked = false, idle = true) => {
    let drawn!: () => void, begun = 0;
    const firstView = new Promise<void>((r) => { drawn = r; }), target = new EventTarget(), listeners = new Map<string, () => void>();
    const timers: { fn: () => void; ms: number }[] = [], idles: { fn: () => void; timeout: number }[] = [];
    startWhen({
      asked, firstView,
      target: { addEventListener: (t: string, fn: () => void) => (listeners.set(t, fn), target.addEventListener(t, fn)),
        removeEventListener: (t: string, fn: () => void) => (listeners.delete(t), target.removeEventListener(t, fn)) },
      idle: idle ? (fn: () => void, o: { timeout: number }) => idles.push({ fn, timeout: o.timeout }) : undefined,
      setTimeout: (fn: () => void, ms: number) => timers.push({ fn, ms }),
    }, () => begun++);
    return { drawn, listeners, timers, idles, target, begun: () => begun };
  };
  const p1 = page(true), p2 = page(), p3 = page(), p4 = page(false, false), p5 = page();
  assert(p1.begun() === 1 && !p1.listeners.size && !p1.timers.length
    && !p2.begun() && ['pointerdown', 'keydown', 'wheel', 'click', 'focusin'].every((t) => p2.listeners.has(t)));
  await tick();
  assert(!p2.begun() && !p2.idles.length);
  await (p2.drawn(), tick());
  assert(p2.idles.length === 1 && p2.idles[0].timeout === IDLE_WAIT && !p2.begun());
  p2.idles[0].fn();
  assert(p2.begun() === 1 && !p2.listeners.size);
  p2.timers.forEach((t) => t.fn());
  p3.target.dispatchEvent(new Event('pointerdown'));
  assert(p2.begun() === 1 && p3.begun() === 1 && !p3.listeners.size);
  await (p3.drawn(), p4.drawn(), tick());
  p3.idles.forEach((i) => i.fn());
  p4.timers.find((t) => t.ms === 0)!.fn();
  p5.timers.find((t) => t.ms === LATEST)!.fn();
  assert(p3.begun() === 1 && p4.begun() === 1 && p5.begun() === 1 && askedFor('#event/x', '', null) && askedFor('', '?walk=zurich-hb', null)
    && askedFor('', '', { layers: { pos: 1, layers: [{ k: 'plan' }] } }) && !askedFor('', '', null)
    && !askedFor('#', '?utm_source=x&fbclid=y', { layers: { pos: 0, layers: [] } }));
});

group('Mountain biking (mtb)');
test('MTB speed model, smoothed heights, routing, lifts, one-way, options, mid-edge, hills, stepping stones, multi-piece lifts', () => {
  const [relaxed, steady, fast] = PRESETS.map((p): MtbPrefs => ({ ...p, max: 5 }));
  const min = (m: number, dz: number, d: Difficulty, p: MtbPrefs) => segmentSeconds(m, dz, d, p) / 60;
  for (const [m, dz, d, p, want] of [
    [5000, 400, 0, steady, 44.2], [5000, 400, 0, relaxed, 65], [5000, 400, 0, fast, 30], [3000, -360, 2, steady, 12.5], [3000, -360, 2, relaxed, 16.7],
    [3000, -360, 2, fast, 9.1], [1000, 150, 3, steady, 31.1], [10_000, -500, 0, steady, 22.5], [10_000, 0, 0, steady, 37.5],
  ] as [number, number, Difficulty, MtbPrefs, number][]) assert(relNear(min(m, dz, d, p), want));
  const rnd = mkRnd(), along = [0];
  while (along.at(-1)! < 1000) along.push(along.at(-1)! + 3 + 6 * rnd());
  const noisy: Trail = { k: 'path', c: along.map((a) => [8.3, 46 + a * dLat, Math.round(1000 + a / 10 + rnd() - 0.5)]) };
  const climbOf = (z: number[]) => z.reduce((a, x, i) => a + (i ? Math.max(0, x - z[i - 1]) : 0), 0);
  const pz = profile(noisy), grades = pz.slice(1).map((x, i) => (x - pz[i]) / (along[i + 1] - along[i])).slice(10, -10).sort((a, b) => a - b);
  const ends = profile({ k: 'track', c: [[8, 46, 1000], [8, 46.001, 1011], [8, 46.002, 1022]] });
  const peak = profile({ k: 'track', c: [[8, 46, 1000], [8, 46.001, 1013], [8, 46.002, 1001]] })[1];
  assert(min(1000, 40, 3, steady) < min(1000, 60, 3, steady) && relNear(segmentSeconds(1000, 60, 3, steady), Math.hypot(1000 / 0.9, 60 / 0.1), 0.001)
    && relNear(segmentSeconds(1000, 10, 4, steady), Math.hypot(1000 / 0.9, 10 / 0.1))
    && [relaxed, steady].every((p) => relNear(segmentSeconds(1000, -100, 5, p), 1000 / 0.9, 0.001))
    && relNear(segmentSeconds(1000, -100, 5, fast), 1000 / ((22 * 0.2) / 3.6), 0.001)
    && !segmentSeconds(0, 5, 0, steady) && segmentSeconds(1000, 900, 0, steady) === segmentSeconds(1000, 400, 0, steady)
    && climbOf(noisy.c.map((p) => p[2])) > 105 && Math.abs(climbOf(pz) - 100) < 3 && Math.abs(grades[grades.length >> 1] - 0.1) < 0.005
    && grades[0] > 0.08 && grades.at(-1)! < 0.12 && ends[0] === 1000 && ends[2] === 1022 && Math.abs(ends[1] - 1011) < 1e-9 && peak < 1013 && peak > 1010);

  const V: ExtLL = [8, 46], S: ExtLL = [8, 46.018], H: ExtLL = [8.004, 46.009];
  const area = (o: { lift?: string; s?: number; u?: 1; flow2way?: boolean } = {}): MtbArea => ({
    n: 'Test', b: [7.99, 46, 8.04, 46.02], places: [{ n: 'Hut', k: 'restaurant', c: H }],
    lifts: o.lift === 'none' ? [] : [{ n: 'Lift', k: o.lift || 'chair_lift', c: [V, [8, 46.0178]], s: o.s, u: o.u }],
    trails: [{ n: 'Road', k: 'track', c: [[8, 46, 1000], [8.03, 46, 1140], [8.03, 46.018, 1260], [8, 46.018, 1400]] },
      { n: 'Flow', k: 'path', d: 2, o: o.flow2way ? undefined : 1, c: [[8, 46.018, 1400], [8.004, 46.009, 1200], [8, 46, 1000]] },
      { n: 'Steep', k: 'path', d: 4, c: [[8, 46.018, 1400], [7.998, 46.009, 1200], [8, 46, 1000]] }],
  });
  const r = mtbRoute(area(), V, H, MTB_PREFS)!, cl = mtbRoute(area({ lift: 'none' }), V, S, { ...MTB_PREFS, max: 5 })!;
  const opts = mtbRouteOptions(area(), S, V, 16, 600);
  const T1: ExtLL = [8.01, 46.01], T2: ExtLL = [8.01 + 60 * lonM, 46.01], T3: ExtLL = [8.02, 46.01], T4: ExtLL = [8.03, 46.01];
  eq(bikeStations({ ...area(), lifts: [{ k: 'gondola', c: [V, T1] }, { k: 'cable_car', c: [V, T2] }, { k: 'funicular', c: [V, T3], u: 1 },
    { k: 'chair_lift', c: [V, T4] }, { k: 'gondola', c: [T1, S], j: 1 }] }), [T1, S]);
  const road = (o?: 1): MtbArea => ({ ...area({ lift: 'none' }), trails: [{ n: 'Long', k: 'track', o, c: [[8.1, 46, 1000], [8.1, 46.02, 1100]] }] });
  const mid: ExtLL = [8.1007, 46.01], north: ExtLL = [8.1, 46.0195], south: ExtLL = [8.1, 46.0005];
  const onR = mtbRoute(road(), mid, north, MTB_PREFS)!, nOn = nearestOn(road(), mid)!;
  const across: MtbArea = { ...road(), trails: [{ n: 'Long', k: 'path', c: [[8.1, 46, 1000], [8.1, 46.02, 1000]] }, { n: 'Round', k: 'track',
    c: [[8.1 - 230 * lonM, 46.01, 1000], [8.1 - 230 * lonM, 46.025, 1000], [8.1 + 230 * lonM, 46.025, 1000], [8.1 + 230 * lonM, 46.01, 1000]] }] };
  const low: ExtLL = [8.2, 46.2], high: ExtLL = [8.2 + 520 * lonM, 46.2];
  const hill: MtbArea = { n: 'Hill', b: [8.2, 46.2, 8.21, 46.21], lifts: [], places: [], trails: [
    { n: 'Switchback', k: 'track', c: [[...low, 1000], [8.2, 46.2 + 700 * dLat, 1075], [high[0], 46.2 + 700 * dLat, 1075], [...high, 1150]] },
    { n: 'Stub', k: 'track', c: [[8.2 + 256 * lonM, 46.2, 1075], [8.2 + 264 * lonM, 46.2, 1075]] }] };
  const upH = mtbRoute(hill, low, high, MTB_PREFS)!, F: ExtLL = [8, 46.1], G: ExtLL = [8, 46.1045];
  const round = (w: number): [number, number, number][] => [[8, 46.1, 1000], [8 + w * lonM, 46.1, 1000], [8 + w * lonM, 46.1045, 1000], [8, 46.1045, 1000]];
  const stones: MtbArea = { n: 'Stones', b: [8, 46.1, 8.02, 46.105], lifts: [], places: [], trails: [
    { n: 'Round', k: 'track', c: round(1350) }, { n: 'Loop', k: 'path', d: 2, c: round(600) },
    { n: 'Spur', k: 'path', d: 3, c: [[8, 46.10225, 1000], [8.01, 46.10225, 1000]] }] };
  const dot: Trail = { n: 'Dot', k: 'track', c: [[8, 46.10225, 1000], [8, 46.10225, 1000]] };
  const M: ExtLL = [8, 46.009], top: ExtLL = [8, 46.0178], at0 = { ...MTB_PREFS, max: 0 as Difficulty };
  const pieces = (j?: 1): MtbArea => ({ ...area(), lifts: [{ n: 'G', k: 'gondola', c: [V, M] }, { n: 'G', k: 'gondola', c: [M, top], j }] });
  const ride1 = distM(V, M) / 5.5, ride2 = distM(M, top) / 5.5, sOf = (a: MtbArea, x: ExtLL, y: ExtLL) => mtbRoute(a, x, y, at0)?.s ?? NaN;
  const unnamed = (j?: 1): MtbArea => ({ ...area(), lifts: pieces(j).lifts.map((l) => ({ ...l, n: undefined })) });
  const llc = (a: MtbArea, x: ExtLL, y: ExtLL) => mtbRoute(a, x, y, at0)?.legs.filter((l) => l.kind === 'lift').length;
  assert(kindsOf(r) === 'lift:Lift trail:Flow' && r.legs.at(-1)!.c.at(-1)![1] === H[1] && !r.up && Math.round(r.down) === 200 && r.s > 600 && r.s < 1800
    && kindsOf(mtbRoute(area(), V, S, MTB_PREFS)) === 'lift:Lift' && kindsOf(mtbRoute(area({ u: 1 }), V, S, MTB_PREFS)) === 'lift:Lift'
    && kindsOf(cl) === 'trail:Road' && Math.round(cl.up) === 400 && relNear(cl.s, 2825, 0.01)
    && kindsOf(mtbRoute(area({ s: 3000 }), V, S, MTB_PREFS)) === 'trail:Road' && kindsOf(mtbRoute(area(), S, V, { ...MTB_PREFS, max: 0 })) === 'trail:Road'
    && kindsOf(mtbRoute(area({ lift: 'gondola' }), S, V, { ...MTB_PREFS, max: 0 })) === 'lift:Lift'
    && kindsOf(mtbRoute(area({ lift: 'gondola' }), S, V, { ...MTB_PREFS, max: 0, noLiftDown: true })) === 'trail:Road'
    && kindsOf(mtbRouteOptions(area({ lift: 'gondola' }), S, V, 16, 600, true).at(-1)!) === 'trail:Flow'
    && kindsOf(mtbRoute(area({ lift: 'gondola' }), V, S, { ...MTB_PREFS, noLiftDown: true })) === 'lift:Lift'
    && mtbRoute(area({ lift: 'none' }), V, S, { ...relaxed, max: 2 })!.s > mtbRoute(area({ lift: 'none' }), V, S, { ...fast, max: 2 })!.s * 2
    && mtbRoute(area(), [9, 47], H, MTB_PREFS) === null && kindsOf(mtbRoute(area({ lift: 'none' }), V, H, MTB_PREFS)) === 'trail:Road trail:Flow'
    && kindsOf(mtbRoute(area({ lift: 'none', flow2way: true }), V, H, MTB_PREFS)) === 'trail:Flow'
    && kindsOf(mtbRoute(area(), S, V, { ...MTB_PREFS, max: 1 })) === 'trail:Road' && kindsOf(mtbRoute(area(), S, V, MTB_PREFS)) === 'trail:Flow'
    && kindsOf(mtbRoute(area(), S, V, { ...MTB_PREFS, max: 5 })) === 'trail:Flow'
    && opts.map((o) => o.hardest).join() === '0,2' && opts[1].s < opts[0].s - 60 && mtbRouteOptions(area(), V, S, 16, 600).length === 1
    && kindsOf(onR) === 'trail:Long' && relNear(onR.legs[0].m, 54, 0.05) && Math.round(onR.up) === 48
    && kindsOf(mtbRoute(road(), [8.1007, 46.005], mid, MTB_PREFS)) === 'trail:Long' && mtbRoute(road(1), mid, south, MTB_PREFS) === null
    && kindsOf(mtbRoute(road(1), south, mid, MTB_PREFS)) === 'trail:Long'
    && kindsOf(mtbRoute(across, [8.1 - 230 * lonM, 46.01], [8.1 + 230 * lonM, 46.01], MTB_PREFS)) === 'trail:Round'
    && relNear(nOn.m, 54, 0.05) && Math.abs(nOn.ll[0] - 8.1) < 1e-9 && Math.abs(nOn.ll[1] - 46.01) < 1e-6 && nearestOn(road(), [8.11, 46.01]) === null
    && kindsOf(upH) === 'trail:Switchback' && relNear(upH.s, 1071, 0.02) && kindsOf(mtbRoute(hill, high, low, MTB_PREFS)) === 'trail:Switchback'
    && mtbRouteOptions(stones, F, G, 16, 600).map((o) => o.hardest).join() === '0,2'
    && kindsOf(mtbRoute(stones, F, G, { ...MTB_PREFS, max: 3 })) === 'trail:Loop'
    && mtbRoute({ ...stones, trails: [stones.trails[2]] }, F, G, { ...MTB_PREFS, max: 3 })!.legs.some((l) => l.kind === 'trail' && l.m > 0)
    && kindsOf(mtbRoute({ ...stones, trails: [stones.trails[0], dot] }, F, G, MTB_PREFS)) === 'trail:Round'
    && relNear(sOf(pieces(1), V, top), 240 + ride1 + ride2, 0.001) && relNear(sOf(pieces(1), M, top), 240 + ride2, 0.001)
    && relNear(sOf(pieces(), M, top), 240 + ride2, 0.001) && relNear(sOf(pieces(1), top, V), 240 + ride1 + ride2, 0.001)
    && relNear(sOf(pieces(1), M, V), 240 + ride1, 0.001) && relNear(sOf(pieces(), V, top), 480 + ride1 + ride2, 0.001)
    && llc(unnamed(1), V, top) === 1 && llc(unnamed(1), top, V) === 1 && llc(unnamed(), V, top) === 2
    && relNear(mtbRoute({ ...area(), lifts: [{ n: 'Lift', k: 'gondola', c: [V, top], s: -1000 }] }, V, S, at0)!.s, 240 + distM(V, top) / 5.5 + 22 / 0.9, 0.02));
});

test('MTB tracking, history storage/sanitization, measured prefs, area overlap & bikesOk', () => {
  const line = (lon: number, z0: number, z1: number, t: Partial<Trail> = {}): Trail =>
    ({ k: 'path', ...t, c: Array.from({ length: 51 }, (_, i) => [lon, 46.05 - i * 0.001, z0 + ((z1 - z0) * i) / 50]) });
  const ride: MtbArea = {
    n: 'Ride', b: [8.2, 46, 8.24, 46.05], places: [], lifts: [{ n: 'Chair', k: 'chair_lift', c: [[8.23, 46.0], [8.23, 46.05]] }],
    trails: [line(8.2, 1500, 1000, { n: 'Down', d: 2 }), line(8.21, 1500, 1000, { n: 'Steep', d: 3 }), line(8.22, 1010, 1000, { n: 'Flat', d: 1, o: 1 }),
      line(8.2302, 1000, 1000, { n: 'Under', k: 'track' }), line(8.24, 1000, 1111, { n: 'Gentle', d: 4 }), line(8.25, 1000, 1000, { n: 'Level', k: 'track' })],
  };
  const rideOn = (fs: Fix[], a = ride) => mtbTally(runTrack<MtbArea, MtbHistory, Stretch>(mtbTrackFix, mtbAdd, fs, a));
  const down = rideOn(mkFixes([8.2, 46.045], [8.2, 46.005], 5)).down2, up = rideOn(mkFixes([8.2, 46.005], [8.2, 46.045], 2));
  assert(down && relNear(down.m, 4448, 0.01) && relNear(down.dz, -400, 0.01) && relNear((down.m / down.s) * 3.6, 18, 0.01)
    && keys(up) === 'up2' && relNear(up.up2.dz, 400, 0.01) && relNear((up.up2.dz / up.up2.s) * 3600, 648, 0.01));
  for (const [x, y0, y1, ms, o, want] of [
    [8.2, 46.005, 46.045, 6, {}, ''], [8.21, 46.005, 46.045, 2, {}, ''], [8.21, 46.045, 46.005, 4, {}, 'down3'],
    [8.22, 46.045, 46.005, 5, {}, 'flat1'], [8.22, 46.005, 46.045, 5, {}, ''], [8.23, 46.005, 46.045, 3, {}, ''],
    [8.2302, 46.005, 46.045, 5, {}, 'flat0'], [8.2, 46.045, 46.005, 5, { acc: 40 }, ''], [8.24, 46.045, 46.005, 2, {}, ''],
    [8.24, 46.005, 46.045, 4, {}, 'flat4'], [8.2, 46.045, 46.005, 5, { simulated: true }, ''],
  ] as [number, number, number, number, Record<string, unknown>, string][]) eq(keys(rideOn(mkFixes([x, y0], [x, y1], ms, o))), want);
  const hair: MtbArea = { ...ride, lifts: [], trails: [{ n: 'Hairpin', k: 'path', d: 2,
    c: [[8.1, 46.02, 1500], [8.1, 46.02 - 500 * dLat, 1450], [8.1 + 40 * lonM, 46.02 - 500 * dLat, 1446], [8.1 + 40 * lonM, 46.02, 1396]] }] };
  const hf = (e: number, s: number, t: number, acc = 5): Fix => ({ ll: [8.1 + e * lonM, 46.02 - s * dLat], acc, t: 1e12 + t * 1000 });
  const hst: MtbTracker = { last: null }, hfs: Fix[] = [], rnd = mkRnd();
  mtbTrackFix(hst, hair, hf(15, 400, 0));
  for (let a = 300, i = 0; a < 740; a += 1.39, i++) hfs.push(hf(a < 500 ? 0 : a < 540 ? a - 500 : 40, a < 500 ? a : a < 540 ? 500 : 1040 - a, i, 20));
  const wander = (fs: Fix[], sigma: number, acc: number) => {
    let ex = 0, ey = 0;
    return fs.map((f) => {
      [ex, ey] = [0.9 * ex + (rnd() * 2 - 1) * sigma * 0.75, 0.9 * ey + (rnd() * 2 - 1) * sigma * 0.75];
      return { ...f, acc, ll: [f.ll[0] + ex * lonM, f.ll[1] + ey * dLat] as ExtLL };
    });
  };
  const s20 = rideOn(wander(mkFixes([8.2, 46.005], [8.2, 46.045], 1.39), 8, 20)).up2;
  const bk = rideOn(wander(mkFixes([8.25, 46.005], [8.25, 46.045], 5), 6, 15)).flat0;
  const idle = wander(Array.from({ length: 600 }, (_, i): Fix => ({ ll: [8.2, 46.02], acc: 15, t: 1e12 + i * 1000 })), 8, 15);
  const full = mkFixes([8.2, 46.045], [8.2, 46.035], 5), jumpy = full.map((f, i) => (i === 40 ? { ...f, ll: [8.25, 46.04] as ExtLL } : f));
  const jt = rideOn(jumpy).down2, ft = rideOn(full).down2, gt = rideOn(full.filter((_, i) => i < 30 || i > 60)).down2;
  assert([0, null].every((sp) => !keys(rideOn(Array.from({ length: 600 }, (_, i): Fix =>
    ({ ll: [8.2, 46.02 + (i % 2 ? 2 : -2) * dLat], acc: 5, t: 1e12 + i * 1000, speed: sp })))))
    && !!mtbTrackFix(hst, hair, hf(15, 450, 5)) && !mtbTrackFix(hst, hair, hf(28, 470, 10))
    && Object.values(rideOn(hfs, hair)).reduce((a, t) => a + t.m, 0) > 440 * 0.75 && s20 && s20.m > 4448 * 0.8 && relNear((s20.m / s20.s) * 3.6, 5, 0.15)
    && bk && bk.m > 4448 * 0.9 && relNear((bk.m / bk.s) * 3.6, 18, 0.1) && Object.values(rideOn(idle)).reduce((a, t) => a + t.m, 0) < 30
    && relNear(rideOn(mkFixes([8.2, 46.005], [8.2, 46.045], 1.4)).up2.m, 4448, 0.02) && jt && relNear(jt.m, ft.m, 0.01) && jt.top < 25
    && gt && Math.abs(ft.s - gt.s - 32) <= 2 && Math.round(rideOn(mkFixes([8.2, 46.045], [8.2, 46.005], 5, { speed: 5.5 })).down2.top) === 20);

  const store = new Map<string, string>();
  let isFull = false;
  const st = { get: (k: string) => store.get(k) ?? null, set: (k: string, v: string) => !isFull && !!store.set(k, v),
    remove: (k: string) => void store.delete(k) };
  const str: Stretch = { k: 'down', d: 2, s: 10, m: 50, dz: -5, top: 20 }, tabA: Kept = { seen2: null, unsaved: [] }, tabB: Kept = { seen2: null, unsaved: [] };
  for (const fn of [() => hold(st, tabA, '2026-12-11', str), () => writeHistory(st, tabA), () => readHistory(st, tabB),
    () => hold(st, tabB, '2026-12-12', str), () => deleteHistory(st), () => writeHistory(st, tabB)]) fn();
  assert(!store.has('history2') && !keys(readHistory(st, { seen2: null, unsaved: [] }))
    && (isFull = true, hold(st, tabB, '2026-12-13', str), writeHistory(st, tabB), isFull = false, writeHistory(st, tabB),
      keys(readHistory(st, tabA)) === '2026-12-13'));
  const bad = migrateHistory({
    '2026-12-12': { down2: { s: 10, m: 50, dz: -5, top: 20 }, up3: { s: 10, m: 50, dz: 5, top: 9 }, up4: { s: 10, m: 50, dz: 5, top: 5 },
      down6: { s: 1, m: 1, dz: 0, top: 1 }, flat1: { s: 0, m: 1, dz: 0, top: 1 }, bogus: { s: 1, m: 1, dz: 0, top: 1 },
      down0: { s: 10, m: 'x', dz: 0, top: 1 }, down1: { s: 10, m: 5, dz: NaN, top: 1 }, flat0: { s: 10, m: 5, dz: 0, top: -1 }, up0: null },
    garbage: { down2: { s: 1, m: 1, dz: 0, top: 1 } }, '2026-12-11': { down2: { s: 10 } }, '2026-12-10': [],
  });
  const dated = mtbSanitize({ '2026-99-99': { 'down2:-10': { s: 10, m: 50, dz: -5, top: 1 } },
    '2026-02-30': { 'down2:-10': { s: 10, m: 50, dz: -5, top: 1 } },
    '2026-02-28': { 'down2:-10': { s: 10, m: 50, dz: -5, top: 1 }, 'down2:x': { s: 1, m: 1, dz: 0, top: 0 } } });
  const days: MtbHistory = {}, signs: MtbHistory = {}, levelUp: MtbHistory = {};
  for (let i = 0; i < MAX_DAYS + 5; i++) mtbAdd(days, nextDay('2026-01-01', i), { k: 'down', d: 1, s: 1, m: 5, dz: -1, top: 18 });
  const measure = (P: MtbPrefs, xs: [MtbKind, Difficulty, number, number][]) => {
    const h: MtbHistory = {};
    xs.forEach(([k, d, m, dz], i) => mtbAdd(h, nextDay('2026-12-01', i % 3), { k, d, m, dz, s: segmentSeconds(m, dz, d, P), top: 30 }));
    return h;
  };
  const mixed: [MtbKind, Difficulty, number, number][] = [['down', 0, 5000, -400], ['down', 2, 3000, -300], ['down', 5, 1000, -200],
    ['flat', 1, 2000, -20], ['flat', 0, 2000, 40], ['up', 0, 4000, 320], ['up', 1, 2000, 200], ['up', 2, 1000, 100]];
  for (const P of [{ kmh: 20, climb: 750, max: 5 }, { kmh: 32, climb: 600, max: 5 }, { kmh: 9, climb: 300, max: 5 }] as MtbPrefs[])
    eq(((h) => ((k) => [k, k && measuredClimb(h, k)])(mtbKmh(h)))(measure(P, mixed)), [P.kmh, P.climb]);
  for (const P of [{ kmh: 24, climb: 900, max: 5 }, { kmh: 12, climb: 450, max: 5 }] as MtbPrefs[])
    eq(mtbKmh(measure(P, [['flat', 0, 5000, 149], ['flat', 1, 2000, 50], ['flat', 2, 1000, 20]])), P.kmh);
  const v1 = { '2026-12-12': { down2: { s: 700, m: 3000, dz: -300, top: 20 }, 'flat0:0': { s: 60, m: 300, dz: 1.5, top: 20 },
    flat4: { s: 700, m: 1000, dz: 20, top: 9 } } }, moved = migrateHistory(v1);
  mtbAdd(signs, '2026-12-12', { k: 'flat', d: 0, s: 60, m: 300, dz: -3, top: 18 });
  mtbAdd(signs, '2026-12-12', { k: 'flat', d: 0, s: 60.04, m: 300.04, dz: 5.004, top: 18.04 });
  for (let i = 0; i < 40; i++) mtbAdd(levelUp, '2026-12-12', { k: 'flat', d: 0, s: 30, m: 120, dz: 2.4, top: 16 });
  const big = { id: 'big', b: [7.99, 46, 8.03, 46.03] as [number, number, number, number] };
  const small = { id: 'small', b: [8, 46, 8.01, 46.01] as [number, number, number, number] };
  const at = (loaded: [string, MtbArea][], ll: ExtLL = [8.005, 46.005]) => mtbAreasAt([big, small], new Map(loaded), ll).map((a) => a.id).join();
  const bigD: MtbArea = { n: 'b', b: big.b, places: [], lifts: [], trails: [{ k: 'path', c: [[8.005, 46.006, 0], [8.005, 46.004, 0]] }] };
  const smD: MtbArea = { n: 's', b: small.b, places: [], trails: [], lifts: [{ k: 'gondola', c: [[8.009, 46.018], [8.0095, 46.019]] }] };
  const A = { id: 'A', b: [8, 46, 8.02, 46.02] as [number, number, number, number] };
  const B = { id: 'B', b: [8.01, 46, 8.03, 46.02] as [number, number, number, number] };
  const pk = (near: typeof A[], lost: typeof A[], start: ExtLL | null, you: ExtLL | null) =>
    ((p) => p && `${p.area.id} ${p.from?.title ?? '-'} ${p.options.length}`)(
      pickArea(near, lost, start && { title: 'top', ll: start }, you, 0, (a, f) => (a.id === 'A' && f[0] < 8.01 ? [`${a.id}`] : [])));
  const j = (...rides: Bikes[][]) =>
    ({ parts: [{ type: 'walk' as const }, ...rides.map((legs) => ({ type: 'ride' as const, legs: legs.map((bikes) => ({ bikes })) }))] });
  assert(keys(bad) === '2026-12-12' && keys(bad['2026-12-12']) === 'down2:-10,up3:+10' && [null, [], 'x', 5].every((x) => !keys(mtbSanitize(x)))
    && mtbKmh(bad) === null && mtbTally(bad).down2?.m === 50 && keys(dated) === '2026-02-28' && keys(dated['2026-02-28']) === 'down2:-10'
    && keys(days).split(',').length === MAX_DAYS && !days['2026-01-01'] && mtbTally(days).down1?.s === MAX_DAYS && mtbKmh(days) === null
    && mtbKmh(measure({ ...MTB_PREFS, max: 5 }, [['down', 2, 1000, -40], ['down', 2, 1000, -300], ['down', 2, 1000, -40], ['down', 2, 1000, -300]])) === 16
    && keys(moved['2026-12-12']) === 'down2:-10,flat0:+0,flat4:+2' && mtbKmh(moved) !== null && measuredClimb(moved, 16) === null
    && !keys(mtbSanitize(v1)) && !keys(mtbSanitize({ d: { 'up0:6': { s: 1, m: 5, dz: 0.3, top: 9 } } }))
    && keys(signs['2026-12-12']) === 'flat0:-2,flat0:+2' && JSON.stringify(signs['2026-12-12']['flat0:+2']) === '{"s":60,"m":300,"dz":5,"top":18}'
    && measuredClimb(levelUp, 16) === null && mtbKmh(levelUp) !== null && measuredClimb({ d: { up0: { s: 599, m: 2000, dz: 150, top: 10 } } }, 16) === null
    && at([['big', bigD], ['small', smD]]) === 'big,small' && at([]) === 'small,big' && at([], [9, 47]) === ''
    && at([['big', { ...bigD, trails: [{ k: 'track', c: [[8.005, 45.99, 0], [8.005, 46.02, 0]] }] }],
      ['small', { ...smD, lifts: [{ k: 'gondola', c: [[8.005, 46.0068], [8.006, 46.008]] }] }]]) === 'big,small'
    && bikesOk(j()) && !bikeReservation(j()) && bikesOk(j([Bikes.UNSPECIFIED], [Bikes.ALLOWED])) && !bikeReservation(j([Bikes.UNSPECIFIED], [Bikes.ALLOWED]))
    && bikesOk(j([Bikes.ALLOWED], [Bikes.RESERVATION])) && bikeReservation(j([Bikes.ALLOWED], [Bikes.RESERVATION]))
    && !bikesOk(j([Bikes.ALLOWED], [Bikes.ALLOWED, Bikes.NONE])) && !bikesOk(j([Bikes.NONE, Bikes.RESERVATION])));
  eq([mtbKmh({ d: { down0: { s: 600, m: 30000, dz: -2000, top: 0 } } }), mtbKmh({ d: { down0: { s: 600, m: 300, dz: -20, top: 0 } } }),
    measuredClimb({ d: { up0: { s: 600, m: 100, dz: 10, top: 0 } } }, 16), measuredClimb({ d: { up0: { s: 600, m: 10000, dz: 1000, top: 0 } } }, 16),
    pk([A], [B], null, [8.002, 46.01]), pk([A], [B], null, [8.028, 46.01]), pk([], [A, B], null, [8.002, 46.01]),
    pk([A, B], [], [8.002, 46.01], [8.028, 46.01]), pk([B], [], [8.002, 46.01], [8.028, 46.01]),
    pk([B], [A], [8.002, 46.01], [8.028, 46.01]), pk([A, B], [], [9, 47], [8.002, 46.01])],
    [40, 6, 100, 2000, 'A your position 1', null, null, 'A top 1', 'B top 0', null, 'A top 0']);
});

if (fs.existsSync('mtb/areas.json')) {
  test('real mtb/ areas: routing, walk bounds, options, place boxes, lift-trail joins', () => {
    const len = (c: ExtLL[]) => c.reduce((s, p, i) => (i ? s + distM(c[i - 1], p) : 0), 0);
    const { all, boxes } = checkRealAreas<MtbArea>('mtb', len, (d, a, b) => mtbRoute(d, a, b, MTB_PREFS),
      (d, a, b) => mtbRouteOptions(d, a, b, MTB_PREFS.kmh, MTB_PREFS.climb), 2 * REACH_M + JOIN_M + 1);
    const seg = (p: ExtLL, a: number[], b: number[]) => {
      const kx = Math.cos((p[1] * Math.PI) / 180) * 111_195, ax = (a[0] - p[0]) * kx, ay = (a[1] - p[1]) * 111_195;
      const dx = (b[0] - a[0]) * kx, dy = (b[1] - a[1]) * 111_195, t = Math.max(0, Math.min(1, -(ax * dx + ay * dy) / (dx * dx + dy * dy || 1e-18)));
      return Math.hypot(ax + t * dx, ay + t * dy);
    };
    const astray = [...all].flatMap(([id, d]) => d.places.filter((p) => !mtbAreasAt(boxes, all, p.c, REACH_M / 111_195).some((a) => a.id === id)));
    const apart = [...all].flatMap(([, d]) => d.lifts.flatMap((l) => [l.c[0], l.c.at(-1)!].flatMap((e) =>
      d.trails.filter((t) => t.c.some((q, i) => i && seg(e, t.c[i - 1], q) < JOIN_M - 1) && !t.c.some((q) => distM(q, e) <= JOIN_M)))));
    assert(!astray.length && ![...all].flatMap(([, d]) => d.places.filter((p) => !nearestOn(d, p.c))).length && !apart.length);
  });
}

group('Ski (ski)');
test('Ski router, waits, tracking, Ski down/there, piste maps, overlap & pickArea', () => {
  const V: ExtLL = [8, 46], S: ExtLL = [8, 46.018], H: ExtLL = [8.012, 46.009];
  const east = (t: number): ExtLL => [8.012, 46.018 - t * 0.018], west = (t: number): ExtLL => [7.999, 46.018 - t * 0.018];
  const area = (liftKind = 'chair_lift'): SkiArea => ({
    n: 'Test', b: [7.99, 46, 8.01, 46.02], places: [{ n: 'Hut', k: 'restaurant', c: H }],
    lifts: [{ n: 'Lift', k: liftKind, c: [V, [8, 46.009], [8, 46.0178]] }],
    pistes: [{ n: 'Red', d: 'intermediate', c: [[8.0003, 46.018], ...[0, 0.25, 0.5, 0.75].map(east), [8.0003, 46.0001]] },
      { n: 'Black', d: 'advanced', c: [[7.9997, 46.018], ...[0, 0.5].map(west), [7.9997, 46.0001]] }],
  });
  const r = skiRoute(area(), V, H, SKI_PREFS)!, opts = skiRouteOptions(area(), S, V, 25), up = skiRoute(area(), V, S, SKI_PREFS)!;
  const halves = (j?: 1): SkiArea => ({ ...area(), lifts: [{ n: 'Lift', k: 'chair_lift', c: [V, [8, 46.009]] },
    { n: 'Lift', k: 'chair_lift', c: [[8, 46.009], [8, 46.0178]], j }] });
  const gond = (j?: 1): SkiArea => ({ ...halves(j), lifts: halves(j).lifts.map((l) => ({ ...l, k: 'gondola' })) });
  const nov = { ...SKI_PREFS, max: 'novice' as const };
  assert(kindsOf(r) === 'lift:Lift piste:Red' && r.legs.at(-1)!.c.at(-1)![1] === H[1] && r.s > 120 && r.s < 1800
    && kindsOf(skiRoute(area(), S, V, SKI_PREFS)) === 'piste:Black' && kindsOf(skiRoute(area(), S, V, { ...SKI_PREFS, max: 'intermediate' })) === 'piste:Red'
    && skiRoute(area(), S, V, { ...SKI_PREFS, max: 'easy' }) === null && opts.map((o) => o.hardest).join() === 'intermediate,advanced' && opts[1].s < opts[0].s
    && skiRouteOptions(area(), V, S, 25).length === 1 && kindsOf(up) === 'lift:Lift'
    && skiRoute(area(), S, [8, 46.0005], { ...SKI_PREFS, max: 'easy' }) === null
    && kindsOf(skiRoute(area('gondola'), S, V, { ...SKI_PREFS, max: 'easy' })) === 'lift:Lift'
    && skiRoute(area('gondola'), S, V, { ...SKI_PREFS, max: 'easy', skisDown: true }) === null
    && kindsOf(skiRouteOptions(area('gondola'), S, V, 25, undefined, true)[0]) === 'piste:Red' && skiRoute(area(), [9, 47], H, SKI_PREFS) === null
    && skiRoute(area(), S, V, { ...SKI_PREFS, kmh: 12 })!.s > skiRoute(area(), S, V, { ...SKI_PREFS, kmh: 40 })!.s * 2
    && skiRoute(area(), V, S, { ...SKI_PREFS, waits: [600] })!.s - up.s === 480 && skiRoute(area(), V, S, { ...SKI_PREFS, waits: [Infinity] }) === null
    && Math.abs(skiRoute(halves(1), V, S, SKI_PREFS)!.s - up.s) < 1 && Math.round(skiRoute(halves(), V, S, SKI_PREFS)!.s - up.s) === 120
    && !!skiRoute(halves(1), [8, 46.009], S, SKI_PREFS)
    && Math.abs(skiRoute(gond(1), [8, 46.0178], [8, 46.009], nov)!.s - skiRoute(gond(), [8, 46.0178], [8, 46.009], nov)!.s) < 1
    && Math.abs(skiRoute(gond(1), [8, 46.0178], V, nov)!.s - skiRoute(area('gondola'), [8, 46.0178], V, nov)!.s) < 1);

  const ski = (fs: Fix[], a = area()) => runTrack<SkiArea, SkiHistory, NonNullable<ReturnType<typeof skiTrackFix>>>(skiTrackFix, skiAdd, fs, a);
  const sDay = (fs: Fix[], a = area()) => ski(fs, a)['2026-12-12'] || {};
  const eRun = mkFixes(east(0.05), east(0.65), 10), red = sDay(mkFixes(east(0.05), east(0.65), 10, { side: 12 })), rt = red.intermediate;
  const under = area('gondola'), tw = area();
  under.pistes.push({ n: 'Under', d: 'easy', c: [[8.0002, 46.0178], [8.0002, 46.001]] });
  tw.pistes[0].w = 1;
  const jumpy = eRun.map((f, i) => (i === 40 ? { ...f, ll: [8.02, 46.01] as ExtLL } : f));
  const twoOff = eRun.map((f, i) => (i === 40 ? { ...f, ll: [8.02, 46.01] as ExtLL } : i === 41 ? { ...f, ll: [8.02, 46.0101] as ExtLL } : f));
  const jt = sDay(jumpy).intermediate, gt = sDay(eRun.filter((_, i) => i < 30 || i > 60)).intermediate, tt = sDay(twoOff).intermediate!;
  const run2 = { ...area(), pistes: [{ n: 'Upper', d: 'intermediate', c: [[8.05, 46.02], [8.05, 46.01]] },
    { n: 'Lower', d: 'easy', c: [[8.05, 46.01], [8.05, 46.0]] }] } as SkiArea;
  const both = sDay(mkFixes([8.05, 46.019], [8.05, 46.001], 10), run2);
  const hair = { ...area(), pistes: [{ n: 'H', d: 'advanced',
    c: [[8.1, 46.02], [8.1, 46.02 - 500 * dLat], [8.1 + 40 * lonM, 46.02 - 500 * dLat], [8.1 + 40 * lonM, 46.02]] }] } as SkiArea;
  const hst: SkiTracker = { last: null }, hf = (e: number, s: number, t: number): Fix =>
    ({ ll: [8.1 + e * lonM, 46.02 - s * dLat], acc: 5, t: 1e12 + t * 1000 });
  skiTrackFix(hst, hair, hf(15, 400, 0));
  const ns = sDay(mkFixes(east(0.05), east(0.65), 10, { jitter: 4 })).intermediate!;
  assert(rt && keys(red) === 'intermediate' && Math.abs(rt.m - 1200) < 15 && Math.abs(rt.s - 120) < 2 && Math.abs((rt.m / rt.s) * 3.6 - 36) < 1 && rt.top < 60
    && Math.round(sDay(mkFixes(east(0.05), east(0.65), 10, { side: 12, speed: 11 })).intermediate!.top) === 40
    && !keys(ski(mkFixes(V, [8, 46.0175], 5))) && !keys(ski(mkFixes(west(1), west(0), 5))) && !keys(ski(mkFixes([8, 46.0175], [8, 46.001], 7), under))
    && !!sDay(mkFixes([8.0004, 46.0175], [8.0004, 46.001], 7), under).easy && !keys(ski(mkFixes(east(0.05), east(0.65), 10, { acc: 40 })))
    && !keys(ski(mkFixes(east(0.3), east(0.3), 1).concat(mkFixes(east(0.3), east(0.31), 0.5))))
    && jt && Math.abs(jt.m - 1200) < 15 && jt.top < 40 && gt && gt.s === 88 && !keys(ski(mkFixes(east(0.05), east(0.65), 10, { simulated: true })))
    && sDay(eRun.flatMap((f) => [f, { ...f }])).intermediate?.s === 120 && !sDay(eRun, tw).intermediate
    && both.intermediate && both.easy && Math.abs(both.intermediate.m + both.easy.m - 2000) < 15
    && !!skiTrackFix(hst, hair, hf(15, 450, 5)) && !skiTrackFix(hst, hair, hf(28, 470, 10))
    && [0, 60, 25].every((sp) => Math.round(sDay(mkFixes(east(0.05), east(0.65), 10, { speed: sp })).intermediate!.top) === 36)
    && Math.abs((ns.m / ns.s) * 3.6 - 36) < 1 && ns.top < 45 && tt.m < 1215 && tt.m > 1100 && tt.top < 40
    && Math.abs(sDay([{ ll: [8.02, 46.01], acc: 5, t: 1e12 - 1000 }, ...eRun]).intermediate!.m - 1200) < 25);

  const straight: SkiArea = { n: 'S', b: [8.2, 46, 8.2, 46.05], lifts: [], places: [], pistes: [{ n: 'L', d: 'easy', c: [[8.2, 46.05], [8.2, 46.0]] }] };
  const noisyRun = (ms: number, sigma: number, hz: number, stop = 0) => {
    const rnd = mkRnd();
    let e = 0, at = 0;
    const t = sDay(Array.from({ length: 400 * hz }, (_, i): Fix => {
      e = 0.7 * e + Math.sqrt(-2 * Math.log(rnd())) * Math.cos(2 * Math.PI * rnd()) * sigma * Math.sqrt(1 - 0.49);
      if (i && (i / hz) % 40 < 40 - stop) at += ms / hz;
      return { ll: [8.2, 46.05 - (at + e) * dLat], acc: 5, t: 1e12 + (i / hz) * 1000 };
    }), straight).easy;
    return { kmh: t ? (t.m / t.s) * 3.6 : 0, s: t?.s ?? 0 };
  };
  const along = (pts: [number, number][]) => sDay(pts.map(([t, m]): Fix => ({ ll: [8.2, 46.05 - m * dLat], acc: 5, t: 1e12 + t * 1000 })), straight).easy;
  const bad = skiSanitize({
    '2026-12-12': { easy: null, bogus: { s: 1, m: 1, top: 1 }, intermediate: { s: 0, m: 1, top: 1 }, advanced: { s: 10, m: 'x', top: 1 },
      expert: { s: 10, m: 5, top: -1 }, freeride: { s: Infinity, m: 5, top: 1 }, novice: { s: 10, m: 50, top: 20 } },
    garbage: { easy: { s: 1, m: 1, top: 1 } }, '2026-12-11': { easy: { s: 10 } }, '2026-12-10': [],
  });
  const days: SkiHistory = {};
  for (let i = 0; i < MAX_DAYS + 5; i++) skiAdd(days, nextDay('2026-01-01', i), { d: 'easy', s: 1, m: 5, top: 18 });
  assert(([[3, 3, 1, 10.3, 11.3], [2, 4, 1, 7.2, 10.5], [10, 2, 5, 35.5, 36.5], [2, 2, 5, 7, 8], [25, 3, 5, 88.5, 91.5]] as const)
    .every(([ms, sig, hz, lo, hi]) => ((nr) => nr.kmh >= lo && nr.kmh <= hi)(noisyRun(ms, sig, hz)))
    && ([[1, 1], [2, 5]] as const).every(([sig, hz]) => ((nr) => nr.kmh > 23 && nr.kmh < 30 && nr.s < 305)(noisyRun(8, sig, hz, 15)))
    && ([[3, 1], [2, 5]] as const).every(([sig, hz]) => noisyRun(0, sig, hz).s < 100)
    && !along([[0, 100], [1, 100], [2, 100], [3, 100], [4, 100], [5, 250], [6, 100], [7, 100]])
    && along([[0, 100], [1, 100], [2, 100], [3, 100], [4, 100], [21, 270]])?.m.toFixed() === '170'
    && !along([[0, 100], [0.2, 85], [0.4, 85], [0.6, 100], [0.9, 100]]) && [null, [], 'x', 5].every((x) => !keys(skiSanitize(x)))
    && skiKmh(bad) === null && skiTally(bad).novice?.m === 50 && Object.keys(days).length === MAX_DAYS && !days['2026-01-01']
    && skiTally(days).easy?.s === MAX_DAYS && skiKmh(days) === null);

  type Trip = Parameters<typeof valleyStop>[0]['best'];
  const rPart = (category: string, to: string) => ({ type: 'ride', line: { category }, to: { quay: { stationName: to } } });
  const trip = (...parts: object[]) => ({ parts }) as Trip, wlk = { type: 'walk' };
  const valley = (best: Trip, ...list: Trip[]) => valleyStop({ best, list: [best, ...list] })?.quay?.stationName ?? null;
  const hm = (t: number) => `${swissParts(t).date} ${swissParts(t).time}`, d13 = (s: string) => fromSwiss('2026-12-13', s);
  const starts: ExtLL[] = [S, V, H, [8, 46.009], [9, 47]], one = starts.map((f) => skiRoute(area('gondola'), f, H, SKI_PREFS)?.s ?? Infinity);
  const tops: SkiArea = { ...area('gondola'), lifts: [...area('gondola').lifts, { k: 'cable_car', c: [[7.9996, 46], [7.9996, 46.0179]] },
    { k: 'chair_lift', c: [[8.012, 46], east(0.02)] }, { k: 'gondola', c: [V, [8, 46.009]] }] };
  const sts = skiStations(tops, H, SKI_PREFS);
  const affine = (ll: ExtLL): [number, number] => [1000 + (ll[0] - 8) * 20_000 - (ll[1] - 46) * 3000, 800 - (ll[1] - 46) * 25_000 + (ll[0] - 8) * 2000];
  const corners: ExtLL[] = [[7.98, 45.99], [8.02, 45.99], [7.98, 46.02], [8.02, 46.02], [8, 46.005]];
  const flat: PisteMap = { url: '', w: 2000, h: 1200, p: corners.map((c) => [...c, ...affine(c)] as [number, number, number, number]) };
  const pNear = (a: [number, number], b: [number, number], px: number) => Math.hypot(a[0] - b[0], a[1] - b[1]) <= px;
  const bent: PisteMap = { ...flat, p: flat.p.map((q, i) => (i === 4 ? [q[0], q[1], q[2] + 40, q[3]] : q)) }, half = mapPixel(bent, [8.01, 46.005]);
  const col: PisteMap = { ...flat, p: [0, 1, 2, 3, 4].map((i) => [8 + i * 0.005, 46 + i * 0.003, 100 + i * 200, 100 + i * 150]) };
  const mvMap: PisteMap = { ...flat, p: flat.p.map(([lon, ...q]) => [lon + 0.01, ...q] as [number, number, number, number]) };
  const pickM = (ids: string[], ll: ExtLL) =>
    ((x) => x && x.id + (x.m === mvMap ? ':moved' : ''))(pickMap({ x: flat, z: [{ url: 'l' }, mvMap], l: { url: 'l' } }, ids, ll));
  const big = { id: 'big', b: [7.99, 46, 8.03, 46.03] as [number, number, number, number] };
  const small = { id: 'small', b: [8, 46, 8.01, 46.01] as [number, number, number, number] };
  const at = (loaded: [string, SkiArea][], ll: ExtLL = [8.005, 46.005], m = 0) => skiAreasAt([big, small], new Map(loaded), ll, m).map((a) => a.id).join();
  const bigD: SkiArea = { ...area(), b: big.b, pistes: [{ d: 'easy', c: [[8.005, 46.006], [8.005, 46.004]] }], lifts: [] };
  const smD: SkiArea = { ...area(), b: small.b, pistes: [], lifts: [{ k: 'drag_lift', c: [[8.009, 46.018], [8.0095, 46.019]] }] };
  const A = { id: 'A', n: 'A', b: area().b, d: area() }, inB: ExtLL = [8.025, 46.012], m = SKI_REACH / 111_195;
  const B = { id: 'B', n: 'B', b: [8.005, 46, 8.03, 46.02] as [number, number, number, number],
    d: { ...area(), b: [8.005, 46, 8.03, 46.02], places: [], pistes: [], lifts: [{ k: 'drag_lift', c: [[8.025, 46.005], [8.026, 46.01]] }] } as SkiArea };
  const pickA = (near: typeof A[], lost: typeof A[], start: ExtLL | null, you: ExtLL | null) =>
    ((p) => p && `${p.area.id} ${p.from?.title ?? '-'} ${p.options.length ? 'way' : 'none'}`)(
      pickArea(near, lost, start && { title: 'top', ll: start }, you, m, (a, f) => skiRouteOptions(a.d, f, H, 25)));
  const there = (named: typeof A[], got: unknown[], atL: typeof A[], tapped: typeof A) =>
    ((t) => `${t.near.map((a) => a.id)}/${t.lost.map((a) => a.id)}`)(loadedThere(named, (a) => !!got[named.indexOf(a)], atL, tapped));
  const cache = new Set([B]), retried = () => ((t) => `${t.near.map((a) => a.id)}/${t.lost.map((a) => a.id)} ${pickA(t.near, t.lost, S, inB)}`)(
    loadedThere([A, B], (a) => cache.has(a), [B, A], A));
  const plan = (got: unknown[], start: ExtLL | null, you: ExtLL | null) =>
    ((t) => pickA(t.near, t.lost, start, you))(loadedThere([B, A], (a) => !!got[[B, A].indexOf(a)], [B, A], B));
  const on = (l: typeof A[], st: ExtLL | null, tr: ExtLL | null, y: ExtLL | null) =>
    ((o) => (o.outside ? 'outside' : o.on ? 'on' : '-'))(startOn(l, st, tr, y, m));
  const r0 = retried();
  cache.add(A);
  assert(skiTimes(area('gondola'), starts, H, SKI_PREFS).every((s, i) => s === one[i] || Math.abs(s - one[i]) < 1e-6)
    && sts.map((x) => x.ll.join()).join(' ') === '8,46.0178 8,46.009' && Math.abs(sts[0].s - skiRoute(tops, sts[0].ll, H, SKI_PREFS)!.s) < 1e-6
    && pNear(mapPixel(flat, [8.011, 46.013]), affine([8.011, 46.013]), 1e-6) && bent.p.every((q) => pNear(mapPixel(bent, [q[0], q[1]]), [q[2], q[3]], 1e-6))
    && pNear(half, affine([8.01, 46.005]), 40) && half[0] > affine([8.01, 46.005])[0]
    && onMap(bent, [8, 46.005]) !== null && onMap(bent, [8.2, 46.005]) === null && onMap(bent, [8, 46.02]) === null
    && mapPixel(col, [8.01, 46.01]).every(Number.isNaN) && onMap(col, [8.01, 46.006]) === null);
  eq([bad, skiKmh({ d: { intermediate: { s: 600, m: 6000, top: 50 } } }),
    skiKmh({ a: { easy: { s: 300, m: 3000, top: 40 } }, b: { advanced: { s: 300, m: 2250, top: 30 } } }),
    skiKmh({ d: { easy: { s: 600, m: 24000, top: 0 } } }), skiKmh({ d: { easy: { s: 600, m: 300, top: 0 } } }),
    valley(trip(wlk, rPart('PB', 'Mid'), wlk, rPart('GB', 'Valley'), wlk, rPart('B', 'Village'), rPart('GB', 'Other'))),
    valley(trip(rPart('B', 'Village')), trip(rPart('FUN', 'Foot'), rPart('IR', 'City'))), valley(trip(wlk), trip(rPart('B', 'Village'), rPart('GB', 'Up'))),
    hm(downAt({ date: '', time: '' }, d13('11:00') + 20_000, 840)), hm(downAt({ date: '', time: '' }, d13('23:50'), 900)),
    hm(downAt({ date: '2026-12-14', time: '09:00' }, d13('23:50'), 600)), hm(downAt({ date: '', time: '08:00' }, d13('11:00'), 600)),
    pickM(['x', 'z'], [8.012, 46.005]), pickM(['x', 'z'], [7.99, 46.005]), pickM(['x', 'l'], [7.95, 46.005]), pickM(['x'], [9, 47]),
    pickM(['z', 'x'], [9, 47]), pickM(['l', 'x'], [9, 47]), pickM(['l', 'x'], [8, 46.005]), pickM(['y'], [8, 46.005]),
    pickM(['y', 'l'], [9, 47]), pickM(['y', 'x'], [8, 46.005]), at([['big', bigD], ['small', smD]]), at([]), at([['small', smD]]),
    at([], [8.0105, 46.005], 0.001), at([], [9, 47]), at([], [8.0312, 46.005], 0.001),
    pickA([B, A], [], S, inB), pickA([B, A], [], inB, V), pickA([A], [B], inB, V), pickA([A], [B], null, V),
    there([A, B], [1, 1], [B], A), there([A, B], [1, 1], [B, A], A), there([A, B], [1, null], [B, A], A), there([A, B], [null, 1], [B], A),
    r0, retried(), plan([null, 1], null, V), plan([null, 1], inB, V), plan([1, 1], S, inB),
    triedIn([B, A], { title: 't', ll: S }, inB, m).map((a) => a.id).join(), triedIn([A, B], null, inB, m).map((a) => a.id).join(),
    on([B], S, inB, inB), on([A], S, [9, 47], null), on([A], null, [9, 47], V), on([A], null, null, V), on([A], null, V, null)],
    [{ '2026-12-12': { novice: { s: 10, m: 50, top: 20 } } }, 40, 36, 80, 5, 'Valley', 'Foot', null,
      '2026-12-13 11:15', '2026-12-14 00:05', '2026-12-14 09:10', '2026-12-13 11:10',
      'z:moved', 'x', 'x', 'x', 'z', 'l', 'x', null, null, 'x', 'big,small', 'small,big', 'small,big', 'big,small', '', 'big',
      'A top way', 'B top none', null, 'A your position way', 'A,B/', 'A,B/', 'A/B', 'B/A', 'B/A null', 'A,B/ A top way',
      'A your position way', null, 'A top way', 'A', 'B,A', 'outside', 'on', 'outside', 'on', '-']);
});

test('Ski busyness: lift matching, resorts, waits, freshness & TTL', () => {
  const theirs: RadarLift[] = [{ name: 'P1 • Zermatt - Furi (Matterhorn-Express)', type: 'gondola', status: 'open' },
    { name: 'O1 • Zermatt - Furi (Pendelbahn)', type: 'cable_car', status: 'open' },
    { name: 'U1 • Furgg - Sandiger Boden', type: 'chairlift', status: 'closed' },
    { name: '3S • Matterhorn Glacier Ride II', type: 'gondola', status: 'open' }];
  const lf = (n: string | undefined, k: string): Lift => ({ n, k, c: [[7.75, 46], [7.76, 46.01]] });
  const one = (n: string, t: string) => matchLifts([lf(n, 'gondola')], [{ name: t, type: 'gondola', status: 'open' }])[0];
  const pc = (c: Lift['c'], j?: 1): Lift => ({ n: 'Furgg - Sandiger Boden', k: 'chair_lift', c, j });
  const r = (id: string, lat: number, lon: number, linked_area: string | null = null, country = 'ch'): RadarResort =>
    ({ id, country, name: id, location: { lat, lon }, linked_area });
  const resorts = [r('adelboden', 46.49, 7.56, 'adelboden-lenk'), r('zermatt', 46.02, 7.75), r('saas-fee', 46.11, 7.93),
    r('cervinia', 45.94, 7.63, null, 'it'), r('near', 45.99, 7.85)];
  const at = (iso: string, kind = 'gondola') => estimateWait(kind, new Date(iso));
  const tue = (hm: string, kind?: string) => at(`2027-01-12T${hm}:00Z`, kind), sat = (hm: string) => at(`2027-01-16T${hm}:00Z`);
  const noon = Date.parse('2026-12-12T11:00:00Z');
  eq([matchLifts([lf('Zermatt - Furi', 'gondola'), lf('Zermatt - Furi', 'cable_car'), lf('Furgg - Sandiger Boden', 'chair_lift'),
    lf('Matterhorn Glacier Ride II', 'gondola'), lf('Furi - Trockener Steg', 'gondola'), lf(undefined, 'chair_lift')], theirs),
    matchLifts([lf('Matterhorn-Express', 'gondola')], theirs)[0], one('Plateau Rosa 3', 'X4 • Plateau Rosa 1'),
    one('Plateau Rosa 3', 'X4 • Plateau Rosa 3'), one('Matterhorn Glacier Ride I', '3S • Matterhorn Glacier Ride II'),
    one('Bambino II', 'B • Bambino 02'), one('Bambino II', 'B • Bambino Ⅰ'), one('Matterhorn Glacier Ride', '3S • Matterhorn Glacier Ride II'),
    matchLifts([pc([[7.7, 46.02], [7.7, 46.03]], 1), pc([[7.7, 46.01], [7.7, 46.02]], 1), pc([[7.7, 46], [7.7, 46.01]])], theirs),
    matchLifts([lf('Skilift Oberdorf', 'platter')], [{ name: 'F • Zauberteppich Oberdorf', type: 'carpet', status: 'open' }])[0],
    resortsFor('adelboden-lenk', [0, 0, 1, 1], resorts).map((x) => x.id), resortsFor('zermatt', [7.65, 45.93, 7.84, 46.03], resorts).map((x) => x.id),
    keepUntil(noon, ['2026-12-12T09:40:00+01:00']), keepUntil(noon, ['2026-12-12T09:40:00+01:00', '2026-12-11T23:30:00Z']),
    keepUntil(noon, []), keepUntil(noon, null)],
    [[0, 1, 2, 3, -1, -1], 0, -1, 0, -1, 0, -1, 0, [2, 2, 2], -1, ['adelboden'], ['zermatt', 'near'],
      noon + RADAR_TTL, Date.parse('2026-12-12T11:30:00Z'), noon + RADAR_TTL, noon + RETRY_MS]);
  assert(!tue('06:00') && !tue('17:00') && sat('08:30') > tue('08:30') && tue('08:30') > tue('11:30') && tue('08:30') > tue('08:30', 'drag_lift')
    && at('2027-02-13T08:30:00Z', 'cable_car') <= 25 && isFresh('2026-12-12T09:40:00+01:00', noon)
    && !isFresh('2026-12-11T13:40:00+01:00', noon) && !isFresh(undefined, noon) && !isFresh('soon', noon));
});

if (fs.existsSync('ski/areas.json')) {
  test('real ski/ areas & ski/maps.json validation', () => {
    const { all, boxes } = checkRealAreas<SkiArea>('ski', (c) => c.length, (d, a, b) => skiRoute(d, a, b, SKI_PREFS),
      (d, a, b) => skiRouteOptions(d, a, b, SKI_PREFS.kmh), 2 * SKI_REACH + SKI_JOIN + 1);
    assert(![...all].flatMap(([id, d]) => d.places.filter((p) => skiAreasAt(boxes, all, p.c, SKI_REACH / 111_195)[0]?.id !== id)).length);
    const maps: Record<string, AreaMaps> = JSON.parse(fs.readFileSync('ski/maps.json', 'utf8'));
    const known = (id: string) => ((d) => [...d.lifts, ...d.pistes].flatMap((l) => l.c).concat(d.places.map((p) => p.c)).map(String))(all.get(id)!);
    for (const [id, entry] of Object.entries(maps)) {
      const list = [entry].flat();
      assert(all.has(id) && list.length > 0
        && list.every((e) => /^https:\/\//.test(e.url) && Object.keys(e).every((k) => ['url', 'w', 'h', 'p'].includes(k))), id);
      for (const m of list) {
        if (!('p' in m)) {
          assert(Object.keys(m).join() === 'url', id);
          continue;
        }
        const errs = m.p.map(([lon, lat, x, y], i) =>
          ((p) => Math.hypot(p[0] - x, p[1] - y))(mapPixel({ ...m, p: m.p.filter((_, j) => j !== i) }, [lon, lat])));
        const miss = [...errs].sort((a, b) => a - b)[m.p.length >> 1];
        const at = new Set(Object.keys(maps).filter((i) => [maps[i]].flat().some((e) => e.url === m.url)).flatMap(known));
        assert(m.p.length >= 4 && new Set(m.p.map(([lon, lat]) => `${lon},${lat}`)).size === m.p.length
          && m.p.every(([, , x, y]) => x >= 0 && x <= m.w && y >= 0 && y <= m.h) && errs.every(Number.isFinite) && miss < m.w * 0.06
          && m.p.every(([lon, lat]) => at.has(`${lon},${lat}`)), id);
      }
    }
  });
}

group('Hiking (hikes.ts)');
test('GPX parsing, CDATA/namespaces/speed, decoding, routeSign, splitTitle, thinning, climb, DIN time, LV95', () => {
  const P2 = '<trkpt lat="47" lon="8"/><trkpt lat="47.01" lon="8.01"/>', gpx = (b: string) => parseGpx(`<gpx>${b}</gpx>`);
  const g1 = parseGpx('<?xml version="1.0"?><gpx><metadata><name>File</name></metadata><trk><name>Gurten &amp; back</name>'
    + '<trkseg><trkpt lat="46.919" lon="7.439"><ele>560.5</ele></trkpt><trkpt lon=\'7.440\' lat=\'46.920\'/></trkseg>'
    + '<trkseg><trkpt lat="46.921" lon="7.441"><ele>600</ele><time>x</time></trkpt></trkseg></trk></gpx>')!;
  const g2 = gpx('<metadata><name><![CDATA[Rundweg]]></name></metadata><rte><rtept lat="47" lon="8"/><rtept lat="47.01" lon="8.01"/></rte>')!;
  const gc = gpx(`<!-- <name>Old</name> <trkpt lat="10" lon="10"/> --><trk><name>Real</name><trkseg>${P2}</trkseg></trk>`)!;
  const gns = parseGpx('<gpx:gpx xmlns:gpx="x"><gpx:trk><gpx:name><![CDATA[A &amp; B]]></gpx:name><gpx:trkseg>'
    + '<gpx:trkpt lat="47" lon="8"><gpx:ele >1000,5</gpx:ele ></gpx:trkpt ><gpx:trkpt lat="0" lon="0"/><gpx:trkpt lat="47.1" lon="8.1"/>'
    + '</gpx:trkseg></gpx:trk></gpx:gpx>')!;
  const gCd = parseGpx('<gpx><metadata><desc><![CDATA[<trkpt lat="10" lon="10"/>]]></desc></metadata><trk><name><![CDATA[Real]]></name><trkseg>'
    + '<trkpt lat="47" lon="8"><desc><![CDATA[<p>see <trkpt lat="40" lon="2"></trkpt></p>]]></desc></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>'
    + '<extensions><![CDATA[<trkpt lat="45" lon="5"/><trkpt lat="45.1" lon="5.1"/>')!;
  const gCd2 = gpx('<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata><trk><name>Real</name><trkseg>'
    + '<trkpt lat="47" lon="8"><ele>5<![CDATA[00]]></ele></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>')!;
  const gEnt = gpx('<trk><trkseg><trkpt lat="47" lon="8"><name>Bench</name></trkpt><trkpt lat="" lon=""/><trkpt lat="47.01" lon="8.01"/></trkseg></trk>'
    + '<metadata><name>A &#9999999; &toString; b</name></metadata>')!;
  for (const [body, want] of [
    ['<metadata><author><name>Max</name></author></metadata>', ''],
    ['<metadata><link href="a"/><name>Gurten</name><link href="b"><text>B</text></link></metadata>', 'Gurten'],
    ['<metadata/><wpt lat="47" lon="8"><name>Parking</name></wpt>', ''],
    ['<metadata><time>t</time></metadata ><wpt lat="47" lon="8"><name>Parking</name></wpt>', ''],
    ['<metadata><desc><![CDATA[Note <!-- unfinished]]></desc><name>Rigi</name></metadata>', 'Rigi'],
    ['<metadata><name>Tour: <![CDATA[A & B]]> &amp; C</name></metadata>', 'Tour: A & B & C'],
    ['<metadata><x:name-en>Wrong</x:name-en><name>Right</name></metadata>', 'Right'],
    ['<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata>', ''],
  ] as const) eq(gpx(`${body}<trk><trkseg>${P2}</trkseg></trk>`)?.name, want);
  const t0 = performance.now();
  for (const xml of ['<trk><trkseg>' + '<trkpt '.repeat(100000) + '</trkseg></trk>',
    '<trk><trkseg><trkpt lat="47" lon="8.1">' + '<ele '.repeat(100000) + '</trkpt>' + P2 + '</trkseg></trk>',
    '<trkpt lat="47" lon="8">'.repeat(40000)]) gpx(xml);
  const bigPts = Array.from({ length: 4000 }, (_, i) => `<!-- c ${i} --><trkpt lat="47.${i}" lon="8"><desc><![CDATA[d]]></desc></trkpt>`).join('');
  const parsedBig = gpx('<trk><trkseg>' + bigPts + '<!-- x -->'.repeat(60000) + '</trkseg></trk>')!;
  const s = '<gpx><trk><name>Grüebli</name></trk></gpx>', le = new Uint8Array([0xff, 0xfe, ...[...s].flatMap((c) => [c.charCodeAt(0), 0])]);
  const latin = '<?xml version="1.0" encoding="ISO-8859-1"?>' + s, lying = '<?xml version="1.0" encoding="utf-16"?>' + s;
  const th = thin(Array.from({ length: 1000 }, (_, i) => i), 10);
  const ptsH = Array.from({ length: 8995 }, (_, i): HikePoint => (i % 6 ? [8, 47 + i / 1e5, 500 + i / 10] : [8, 47 + i / 1e5]));
  const thH = thinHike(ptsH, 1500), oh = ownHeights(Array.from({ length: 1496 }, (_, i): HikePoint => (i && i % 5 === 0 ? [8, 47] : [8, 47, 500 + i])));
  const [e, n] = toLv95(7.438632495, 46.951082877);
  assert(g1.name === 'Gurten & back' && g1.points.length === 3 && g1.points[0][2] === 560.5 && g1.points[1].length === 2
    && g2.points.length === 2 && g2.name === 'Rundweg' && !gpx('<wpt lat="47" lon="8"/>') && !parseGpx('not xml')
    && !gpx('<trkpt lat="91" lon="8"/><trkpt lat="x" lon="8"/>')
    && gpx('<trk><name>Rec</name><trkseg/></trk><rte><name>Plan</name><rtept lat="47" lon="8"/><rtept lat="47.1" lon="8.1"/></rte>')!.name === 'Plan'
    && gpx(`<trk><extensions><x:c>M</x:c></extensions><name>Garmin</name><trkseg>${P2}</trkseg></trk>`)!.name === 'Garmin'
    && parseGpx(`<gpx version="1.0"><name>Napf</name><trk><trkseg>${P2}</trkseg></trk></gpx>`)!.name === 'Napf'
    && gc.name === 'Real' && gc.points.length === 2 && gns.points.length === 2 && gns.points[0][2] === 1000.5 && gns.name === 'A &amp; B'
    && parseGpx(`<g:gpx><g:metadata><g:author><g:name>Max</g:name></g:author></g:metadata><g:trk><g:trkseg>${P2}</g:trkseg></g:trk></g:gpx>`)!.name === ''
    && parseGpx(`<g:gpx version="1.0"><g:wpt lat="47" lon="8"><g:name>Parking</g:name></g:wpt><g:trk><g:trkseg>${P2}</g:trkseg></g:trk></g:gpx>`)!.name === ''
    && gCd.name === 'Real' && gCd.points.length === 2 && gCd.points[0][1] === 47 && gCd.points[1][1] === 47.01
    && gCd2.name === 'Real' && gCd2.points[0][2] === 500 && gEnt.points.length === 2 && gEnt.name === 'A &#9999999; &toString; b'
    && parsedBig.points.length === 4000 && performance.now() - t0 < 2000 && decodeGpx(le) === s
    && decodeGpx(Uint8Array.from(latin, (c) => c.charCodeAt(0))) === latin && decodeGpx(new TextEncoder().encode(s)) === s
    && decodeGpx(new TextEncoder().encode(lying)) === lying && routeSign('s:38.01')!.kind === 'Regional' && routeSign('s:379.00')!.kind === 'Local'
    && routeSign('g:abc') === null && routeSign('s:x') === null && splitTitle('Aareweg').stretch === ''
    && splitTitle('(Only brackets)').name === '(Only brackets)' && splitTitle('Säntis (2502 m)').name === 'Säntis (2502 m)'
    && splitTitle('Track (1)').stretch === ''
    && th.length === 10 && th[0] === 0 && th[9] === 999 && thin([1, 2], 10).length === 2 && thinHike([[8, 47], [8.1, 47.1]], 1).length === 1
    && !thinHike([[8, 47]], 0).length && thH.length === 1500 && thH[0][1] === ptsH[0][1] && thH[1499][1] === ptsH[8994][1]
    && thH.every((p) => p[2] != null && Math.abs(p[2] - (500 + (p[1] - 47) * 1e4)) < 1)
    && thinHike(Array.from({ length: 3000 }, (_, i): HikePoint => [8, 47 + i / 1e5]), 1500).every((p) => p.length === 2)
    && oh.length === 300 && oh.every(Number.isFinite) && Math.abs(hikeKm([[7.44, 46.95], [7.44, 46.96]]) - 1.112) < 0.01
    && Math.abs(e - 2600000) < 2 && Math.abs(n - 1200000) < 2);
  eq([routeSign('s:2.09'), splitTitle('Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)'),
    joinParts([[[0, 0], [1, 0]], [[2, 0], [1, 0]], [[-1, 0], [0, 0]]]), joinParts([[[0, 0], [1, 0]], [[2, 0], [3, 0]], [[1, 0], [2, 0]]]).map((p) => p[0]),
    joinParts([]).length, climb([500, 501, 500, 501, 500]), climb([500, 600, 550, NaN, 700]),
    hikeMinutes(8, 0, 0), hikeMinutes(4, 600, 0), formatDuration(152), formatDuration(120), formatDuration(2)],
    [{ n: 2, kind: 'National' }, { name: 'Gantrisch-Panoramaweg', stretch: 'Plaffeien (Zollhaus) – Gurnigelbad' },
      [[-1, 0], [0, 0], [0, 0], [1, 0], [1, 0], [2, 0]], [0, 1, 1, 2, 2, 3], 0, { up: 0, down: 0 }, { up: 250, down: 50 },
      120, 150, '2 h 30 min', '2 h', '5 min']);
});

const python = process.env.PYTHON ?? (process.platform === 'win32' ? 'python' : 'python3');
if (spawnSync(python, ['-c', 'import osmium'], { stdio: 'ignore' }).status === 0) {
  group('Python build_mtb.py & build_ski.py');
  const toolsDir = fileURLToPath(new URL('.', import.meta.url));
  const runPy = <T,>(prefix: string, script: string): T => {
    const dir = fs.mkdtempSync(join(tmpdir(), prefix));
    try {
      fs.writeFileSync(join(dir, 't.py'), script);
      return JSON.parse(execFileSync(python, [join(dir, 't.py'), join(dir, 't.osm.pbf'), toolsDir], { encoding: 'utf8' })) as T;
    } finally { fs.rmSync(dir, { recursive: true, force: true }); }
  };

  test('build_mtb.py synthetic PBF extract', () => {
    type Feat = { n?: string; k?: string; r?: string; d?: number; o?: 1; u?: 1; s?: number; j?: 1; c: number[][] };
    const [out, split] = runPy<[[string, { n: string; lifts: Feat[]; trails: Feat[]; places: Feat[] }][], string[]]>('mtb-build-', `
import json, sys, osmium
sys.path.insert(0, sys.argv[2])
import build_mtb
D, G, F, P, T, Y, N = dict, 'gondola', 'funicular', 'path', 'track', 'yes', 'no'
nodes, ways, rels, pois = {}, [], [], []
def nid(p):
    return nodes.setdefault(p, len(nodes) + 1)
def way(pts, **tags):
    ways.append((len(ways) + 100, [nid(p) for p in pts], {k.replace('_', ':'): v for k, v in tags.items()}))
    return ways[-1][0]
for pts, t in [
    ([(8.0, 46.02), (8.0, 46.0)], D(aerialway=G, name='G')), ([(8.005, 46.0), (8.005, 46.01)], D(aerialway='chair_lift', name='Ch')),
    ([(8.006, 46.0), (8.006, 46.01)], D(aerialway='chair_lift', name='Cy', aerialway_bicycle='summer')),
    ([(8.008, 46.0), (8.008, 46.01)], D(aerialway=G, name='Gn', bicycle=N)), ([(8.01, 46.0), (8.01, 46.005)], D(railway=F, name='Fu')),
    ([(8.009, 46.0), (8.009, 46.01)], D(aerialway='cable_car', name='Farm', aerialway_occupancy='4')),
    ([(8.011, 46.0), (8.011, 46.01)], D(aerialway='t-bar', name='Tb', bicycle=Y)), ([(8.03, 46.0), (8.03, 46.01)], D(aerialway=G, name='Far2', bicycle=Y)),
    ([(7.99, 45.995), (8.04, 45.995), (8.04, 46.025), (7.99, 46.025), (7.99, 45.995)], D(landuse='winter_sports', name='Ski G')),
    ([(9.002, 46.0), (9.002, 46.02)], D(aerialway=G, name='Bikelift')), ([(9.004, 46.012), (9.004, 46.02)], D(aerialway=G, name='Flatlift')),
    ([(9.02, 46.0), (9.02, 46.005)], D(aerialway=G, name='Townlift')), ([(9.01, 46.0), (9.01, 46.003)], D(railway=F, name='Schrägaufzug X', bicycle=Y)),
    ([(8.033, 46.008), (8.0303, 46.0103), (8.0345, 46.0145), (8.037, 46.018)], D(highway=T, name='Link')),
    ([(8.0345, 46.0145), (8.0345, 46.024)], D(highway=P, name='T2', mtb_scale='1')),
    ([(8.024, 46.019), (8.025, 46.019), (8.026, 46.019), (8.026, 46.021), (8.024, 46.021), (8.024, 46.019)], D(highway=P, name='Ring', mtb_scale='1')),
    ([(8.031, 46.0), (8.031, 46.005)], D(aerialway=G, name='Slow', bicycle=Y, aerialway_duration='35')),
    ([(8.031, 46.005), (8.031, 46.01)], D(aerialway=G, name='Slow', bicycle=Y, aerialway_duration='40')),
    ([(8.024, 46.0), (8.024, 46.005), (8.024, 46.01)], D(aerialway=G, name='Neg', bicycle=Y, aerialway_duration='-5')),
    ([(8.0, 46.0), (8.0, 46.01), (8.00001, 46.02), (8.0, 46.03)], D(highway=P, name='Flow', mtb_scale='1;2')),
    ([(8.0, 46.01), (8.003, 46.012)], D(highway=P, name='Bikes ok', bicycle=Y)), ([(8.0, 46.03), (8.03, 46.03)], D(highway='residential', name='Dead end')),
    ([(8.0, 46.01), (8.0105, 46.0055)], D(highway=T, name='To lift')), ([(9.0, 46.0), (9.0, 46.01)], D(aerialway=G, name='Solo', bicycle=Y)),
    ([(10.0, 46.0), (10.0, 46.01)], D(aerialway=G, name='Tiny', bicycle=Y)),
]:
    way(pts, **t)
for a, b in ((46.0, 46.003), (46.003, 46.006), (46.006, 46.009)):
    way([(8.02, a), (8.02, b)], railway=F, name='Fn', bicycle=Y, aerialway_duration='3')
for x, n, split_br, rev in [(8.022, 'Lp', False, False), (8.023, 'Lq', True, False), (8.021, 'Lr', True, True)]:
    ft = D(railway=F, name=n, bicycle=Y)
    way([(x, 46.0), (x, 46.003)], **ft)
    way([(x, 46.004), (x, 46.008)], **ft)
    for dx, r in ((0.0002, rev), (-0.0002, False)):
        if split_br:
            way([(x, 46.003), (x + dx, 46.0035)], **ft)
            way([(x, 46.004), (x + dx, 46.0035)] if r else [(x + dx, 46.0035), (x, 46.004)], **ft)
        else:
            way([(x, 46.003), (x + dx, 46.0035), (x, 46.004)], **ft)
p1 = lambda **kw: D(highway=P, mtb_scale='1', **kw)
t1 = lambda **kw: D(highway=T, mtb_scale='1', **kw)
for x, y0, y1, n, t in [
    (8.0125, 46.0, 46.01, 'Vehicle no', t1(vehicle=N)), (8.0135, 46.0, 46.01, 'Sidepath', p1(bicycle='use_sidepath')),
    (8.0145, 46.0, 46.01, 'Access no', p1(access=N, bicycle=Y)), (8.0155, 46.0, 46.01, 'Fwd no', p1(bicycle_forward=N)),
    (8.0165, 46.0, 46.01, 'Round', p1(junction='roundabout')), (8.0175, 46.0, 46.01, 'Both', D(highway=P, mtb_type='downhill', oneway=N, mtb_scale='2')),
    (8.0185, 46.0, 46.01, 'Bike both', p1(oneway=Y, oneway_bicycle=N)), (8.039, 46.0, 46.008, 'Fwd yes', t1(bicycle=N, bicycle_forward=Y)),
    (8.0393, 46.0, 46.008, 'Veh back', p1(vehicle_backward='private')), (8.0396, 46.0, 46.008, 'Bike veh', p1(bicycle=Y, vehicle_backward='private')),
    (8.036, 46.0, 46.008, 'Fwd sidepath', p1(bicycle_forward='use_sidepath')), (8.037, 46.0, 46.008, 'Back private', p1(bicycle_backward='private')),
    (8.038, 46.0, 46.008, 'Oneway fwd no', p1(oneway=Y, bicycle_forward=N)), (8.0236, 46.009, 46.011, 'Pass', p1()),
    (8.025, 46.0, 46.01, 'Agri', t1(access='agricultural;forestry')), (8.026, 46.0, 46.01, 'Delivery', t1(vehicle='delivery')),
    (8.027, 46.0, 46.01, 'Both no', p1(bicycle_forward=N, bicycle_backward='dismount')), (8.001, 46.0, 46.001, 'Steep', D(highway=P, mtb_scale='6')),
    (8.002, 46.0, 46.01, 'Hike', D(highway=P)), (8.0035, 46.0, 46.01, 'No bikes', t1(bicycle=N)),
    (8.003, 46.01, 46.0, 'One way', D(highway=P, bicycle='designated', oneway='-1')),
    (8.004, 46.005, 46.015, 'Down', D(highway=P, mtb_scale='3', mtb_type='downhill')), (8.0, 46.03, 46.036, 'Edge', p1()),
    (8.002, 46.036, 46.037, 'Abroad', p1()), (9.0, 46.0, 46.032, 'Far', D(highway=P, mtb_scale='2')),
    (10.0, 46.0, 46.009, 'Short', D(highway=P, mtb_scale='2')),
]:
    way([(x, y0), (x, y1)], name=n, **t)
r1, r2, r3 = [way([(x, 46.0), (x, 46.01)], highway=P, name=n) for x, n in ((8.007, 'Routed'), (8.028, 'Named route'), (8.029, 'Plain route'))]
rels += [(400, [r1], D(route='mtb', ref='644')), (401, [r1], D(route='mtb', ref='1')),
    (402, [r2], D(route='mtb', name='Panorama')), (403, [r3], D(route='mtb'))]
pois += [
    ((8.0245, 46.005), D(amenity='restaurant', name='Mid lift')), ((8.0, 45.999), D(place='village', name='Low')),
    ((8.0, 46.021), D(place='village', name='High')), ((8.0003, 46.0302), D(amenity='cafe', name='Top')),
    ((8.0002, 46.0101), D(amenity='bicycle_repair_station')), ((8.0004, 46.0201), D(tourism='alpine_hut', name='Hut')),
    ((8.0, 46.0), D(amenity='restaurant')), ((8.0, 45.98), D(shop='bicycle', name='Bikes')), ((8.02, 46.006), D(railway='station', name='Mid')),
]
w = osmium.SimpleWriter(sys.argv[1])
for p, i in nodes.items():
    w.add_node(osmium.osm.mutable.Node(id=i, location=p))
for i, (p, tags) in enumerate(pois):
    w.add_node(osmium.osm.mutable.Node(id=1000 + i, location=p, tags=tags))
for i, n, tags in ways:
    w.add_way(osmium.osm.mutable.Way(id=i, nodes=n, tags=tags))
for i, m, tags in rels:
    w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in m], tags=tags))
w.close()
r = build_mtb.read([sys.argv[1]])
at = lambda p: None if p[1] > 46.035 else 1000 + (p[1] - 46) * 10000
built = build_mtb.finish(build_mtb.group(build_mtb.bike_lifts(r, at), r.ways, r.resorts), at, r.places, r.towns, r.resorts)
big = [('Big', [7.0, 46.0, 7.2, 46.2], [[(7.0, 46.0), (7.2, 46.0), (7.2, 46.2), (7.0, 46.2), (7.0, 46.0)]])]
towns = [('Main', (7.05, 46.04)), ('Side', (7.15, 46.04)), ('Out', (7.21, 46.04))]
part = lambda x, n, m: {'lifts': [{'n': n, 'k': G, 'c': [(x, 46.05), (x, 46.05 + m)]}], 'ways': []}
split = build_mtb.finish([part(7.05, 'LA', .1), part(7.15, 'LB', .01), part(7.19, 'LC', .01), part(7.3, 'LD', .01)], lambda p: 1000, [], towns, big)
assert build_mtb.dp([(8, 46), (8, 46), (8, 46)], 2) == [(8, 46), (8, 46)]
g = lambda n, *c: {'n': n, 'k': F, 'c': list(c)}
j1, _ = build_mtb.join_lifts([g('Li', (8, 46), (8, 46.003)), g('Li', (8, 46.003), (8, 46.004), (8, 46.008)),
    g('Li', (8, 46.003), (8.0002, 46.0035), (8, 46.004))], lambda p: False)
j2, _ = build_mtb.join_lifts([D(g('East', (8, 46), (8, 46.001)), k=G), D(g('', (8, 46.002), (8, 46.001)), k=G),
    D(g('West', (8, 46.002), (8, 46.003)), k=G)], lambda p: False)
assert [l['c'] for l in j1] == [[(8, 46), (8, 46.003), (8, 46.004), (8, 46.008)]] and sorted(l['n'] for l in j2) == ['East', 'West']
for tags, want in [
    ({'highway': P, 'oneway:bicycle': N, 'vehicle:backward': N}, 0), ({'oneway:bicycle': N, 'bicycle:backward': N}, 1),
    ({'oneway:bicycle': N, 'access:forward': 'private', 'access:backward': 'forestry'}, None),
    ({'oneway:bicycle': N, 'vehicle': N, 'vehicle:forward': Y}, 1),
]:
    assert build_mtb.direction(tags) == want
print(json.dumps([built, [a['n'] for _, a in split]]))
`);
    const a = out[1][1], tr = (n: string) => a.trails.find((t) => t.n === n)!, bare = ({ c: _, ...g }: Feat) => g;
    eq([out.map(([id, x]) => [id, x.n]), out[0][1].lifts.map((l) => l.n).sort(), split.sort(),
      a.lifts.filter((l) => !['Fn', 'Lp', 'Lq', 'Lr'].includes(l.n!)).map(bare).sort((x, y) => x.n!.localeCompare(y.n!)),
      a.lifts.filter((l) => l.n === 'Fn').map((l) => [l.c, l.s, l.j]), a.lifts.find((l) => l.n === 'G')!.c, a.trails.map((t) => t.n).sort(),
      [tr('Named route').r, tr('Plain route').r], a.lifts.filter((l) => l.n === 'Lp').map((l) => l.c.length),
      a.lifts.filter((l) => l.n === 'Lq').map((l) => l.c.length), a.lifts.filter((l) => l.n === 'Lr').map((l) => [l.c[0], l.c.length]),
      tr('Pass').c, tr('Link').c, tr('Ring').c.map((p) => p.slice(0, 2)),
      ['Fwd no', 'Round', 'Both', 'Bike both', 'Fwd sidepath', 'Back private', 'Fwd yes', 'Veh back', 'Bike veh'].map((n) => [tr(n).o, tr(n).c[0][1]]),
      bare(tr('Flow')), tr('Flow').c, tr('Steep').d, bare(tr('Routed')), bare(tr('Bikes ok')), [tr('One way').o, tr('One way').c[0]],
      [tr('Down').o, tr('Down').c[0]], tr('Edge').c, a.places.map((p) => `${p.n} ${p.k}`).sort()],
      [[['low', 'Low'], ['ski-g', 'Ski G']], ['Bikelift', 'Solo'], ['Big', 'Out', 'Out · LC', 'Side'],
        [{ n: 'Cy', k: 'chair_lift' }, { n: 'Far2', k: 'gondola' }, { n: 'Fu', k: 'funicular', u: 1 }, { n: 'G', k: 'gondola', u: 1 },
          { n: 'Neg', k: 'gondola' }, { n: 'Slow', k: 'gondola' }],
        [[[[8.02, 46], [8.02, 46.003], [8.02, 46.006]], 120, undefined], [[[8.02, 46.006], [8.02, 46.009]], 60, 1]], [[8, 46], [8, 46.02]],
        ['Access no', 'Back private', 'Bike both', 'Bike veh', 'Bikes ok', 'Both', 'Down', 'Edge', 'Flow', 'Fwd no', 'Fwd sidepath', 'Fwd yes', 'Link',
          'Named route', 'One way', 'Pass', 'Plain route', 'Ring', 'Round', 'Routed', 'Steep', 'T2', 'To lift', 'Veh back'],
        ['Panorama', 'MTB'], [5], [5], [[[8.021, 46], 5]], [[8.0236, 46.009, 1090], [8.0236, 46.01, 1100], [8.0236, 46.011, 1110]],
        [[8.0303, 46.0103, 1103], [8.0345, 46.0145, 1145]], [[8.024, 46.019], [8.026, 46.019], [8.026, 46.021], [8.024, 46.021], [8.024, 46.019]],
        [[1, 46.01], [1, 46], [undefined, 46], [undefined, 46], [1, 46.008], [1, 46], [1, 46], [1, 46], [undefined, 46]],
        { n: 'Flow', d: 2, k: 'path' }, [[8, 46, 1000], [8, 46.01, 1100], [8, 46.02, 1200], [8, 46.03, 1300]], 5, { n: 'Routed', r: '1', k: 'path' },
        { n: 'Bikes ok', k: 'path' }, [1, [8.003, 46, 1000]], [1, [8.004, 46.015, 1150]], [[8, 46.03, 1300], [8, 46.036, 1300]],
        ['Hut alpine_hut', 'Repair station bicycle_repair_station', 'Top cafe']]);
  });

  test('build_ski.py synthetic PBF extract', () => {
    type Feat = { n?: string; k?: string; r?: string; d?: string; s?: number; j?: 1; c: number[][] };
    const out = runPy<{ lifts: Feat[]; pistes: Feat[]; places: Feat[] }>('ski-build-', `
import json, sys, osmium
sys.path.insert(0, sys.argv[2])
import build_ski
D, TB, G, DH, R = dict, 't-bar', 'gondola', 'downhill', 'restaurant'
w = osmium.SimpleWriter(sys.argv[1])
def node(i, lon, lat, **tags):
    w.add_node(osmium.osm.mutable.Node(id=i, location=(lon, lat), tags=tags))
def way(i, nodes, **tags):
    w.add_way(osmium.osm.mutable.Way(id=i, nodes=nodes, tags={k.replace('_', ':'): v for k, v in tags.items()}))
def rel(i, ways, **tags):
    w.add_relation(osmium.osm.mutable.Relation(id=i, members=[('w', x, '') for x in ways], tags={k.replace('_', ':'): v for k, v in tags.items()}))
for i, lon, lat in [
    (1, 8, 46), (2, 8, 46.0034), (3, 8, 46.00346), (4, 8, 46.0081), (10, 8.01, 46), (11, 8.01, 46.01), (12, 8.01, 46.01004),
    (20, 8.02, 46), (21, 8.02, 46.011), (22, 8.02, 46.027), (30, 8.03, 46), (31, 8.03, 46.005), (32, 8.03, 46.01), (40, 8.04, 46), (41, 8.04, 46.005),
    (45, 8.025, 46), (46, 8.025, 46.01), (47, 8.025, 46.0102), (48, 8.025, 46.02), (42, 8.045, 46), (43, 8.045, 46.0045), (44, 8.045, 46.00425),
    (50, 8.05, 46.01), (51, 8.05, 46), (52, 8.06, 46.01), (53, 8.06, 46), (54, 8.065, 46.01), (55, 8.065, 46), (56, 8.068, 46.01), (57, 8.068, 46),
    (58, 8.069, 46.01), (59, 8.069, 46), (61, 8.0695, 46), (62, 8.0705, 46), (63, 8.0705, 46.001), (64, 8.0695, 46.001),
]:
    node(i, lon, lat)
for i, lon, lat, a in [(60, 8.07, 46.0005, R), (65, 8.07, 46.0005, 'cafe'), (66, 8.09, 46, R)]:
    node(i, lon, lat, amenity=a, name='Hut')
for i, ns, t in [
    (100, [1, 2], D(aerialway=TB, name='Zw', aerialway_duration='5:40')), (101, [2, 3], D(aerialway=TB, name='Zw', aerialway_duration='5:40')),
    (102, [3, 4], D(aerialway=TB, name='Zw', aerialway_duration='5:40')), (110, [10, 11], D(aerialway='drag_lift', name='Bf')),
    (111, [11, 12], D(aerialway='drag_lift', name='Bf')), (120, [20, 21], D(aerialway=G, name='Ku', aerialway_duration='4.7')),
    (121, [21, 22], D(aerialway=G, name='Ku', aerialway_duration='6.1')), (125, [45, 46], D(aerialway=G, name='Mn', aerialway_duration='5')),
    (126, [46, 47], D(aerialway=G, name='Mn')), (127, [47, 48], D(aerialway=G, name='Mn', aerialway_duration='6')),
    (130, [30, 31], D(aerialway='platter', name='Ma')), (131, [32, 31], D(aerialway='platter', name='Ma')),
    (140, [40, 41], D(aerialway=TB, name='Tb', aerialway_duration='5')), (141, [41, 40], D(aerialway=TB, name='Tb', aerialway_duration='5')),
    (142, [42, 43], D(aerialway=TB, name='Rv')), (143, [43, 44], D(aerialway=TB, name='Rv')),
    (300, [50, 51], D(piste_type=DH, name='Couloir', piste_difficulty='extreme')), (301, [52, 53], D(piste_type=DH)),
    (302, [54, 55], D(piste_type=DH, name='Own', piste_difficulty='advanced')), (303, [56, 57], D(piste_type=DH)),
    (304, [58, 59], D(piste_type=DH)), (310, [61, 62, 63, 64, 61], D(amenity=R, name='Hut', building='yes')),
]:
    way(i, ns, **t)
rel(400, [301, 302, 303], route='piste', piste_type=DH, name='Rel', piste_ref='7', piste_difficulty='easy')
rel(401, [303], route='piste', piste_type=DH, name='Other')
rel(402, [304], route='piste', piste_type='nordic', name='Loipe')
w.close()
r = build_ski.Read()
r.apply_file(sys.argv[1], locations=True)
r.finish()
build_ski.chain_lifts(r.lifts)
print(json.dumps({'lifts': r.lifts, 'pistes': r.pistes, 'places': r.places}))
`);
    const pcs = (n: string) => out.lifts.filter((l) => l.n === n).map((l) => [l.s, l.j]);
    const pi = (lon: number) => (({ c: _, ...p }: Feat) => p)(out.pistes.find((q) => q.c[0][0] === lon)!);
    eq([['Zw', 'Bf', 'Ku', 'Mn', 'Ma', 'Tb', 'Rv'].map(pcs), [8.05, 8.06, 8.065, 8.068, 8.069].map(pi), out.places.map((p) => `${p.n} ${p.k} ${p.c}`)],
      [[[[143, undefined], [3, 1], [195, 1]], [[undefined, undefined], [undefined, 1]], [[282, undefined], [366, undefined]],
        [[300, undefined], [undefined, 1], [360, undefined]], [[undefined, undefined], [undefined, undefined]],
        [[300, undefined], [300, undefined]], [[undefined, undefined], [undefined, undefined]]],
        [{ n: 'Couloir', d: 'freeride' }, { n: 'Rel', r: '7', d: 'easy' }, { n: 'Own', r: '7', d: 'advanced' }, {}, {}],
        ['Hut cafe 8.07,46.0005', 'Hut restaurant 8.09,46', 'Hut restaurant 8.0699,46.0004']]);
  });
}
finish('extensions');
