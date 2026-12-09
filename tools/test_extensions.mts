// The add-on host (src/extensions/host.ts) and the extension points (slots.ts): what is installed on a new and on a
// used device, Get, switching off and on again (everything undone, nothing doubled), failures, an add-on switched off
// while it starts, what the device and the Kante engine must have, Remove, and storage that throws. Offline; exit code
// 1 on any failure. Also when the add-ons start on a page (start-time.ts).
//
//   node tools/test_extensions.mts

// The host and the extension points, by their addresses: their types reach into the page's modules (the DOM's types),
// which this config checks without (as test_walkrefine.mts does). What the test uses of them:
type Disposer = () => void;
interface ExtensionContext {
  signal: AbortSignal;
  contribute(slot: string, item: unknown): void;
  onDispose(fn: Disposer): void;
}
interface ExtensionModule { activate: (ctx: ExtensionContext) => void | Promise<void> }
interface ExtensionManifest {
  id: string; name: string; summary: string; description: string; version: string; icon: { path: string; color: string };
  requires?: { webgl?: boolean; camera?: boolean; secureContext?: boolean };
  kante?: { needs?: { feature: string; for: string }[]; uses?: { feature: string; for: string }[] };
  links?: string[];
  load: () => Promise<ExtensionModule>;
}
interface Storage { getItem(k: string): string | null; setItem(k: string, v: string): void; removeItem(k: string): void }
interface HostDeps {
  catalog: ExtensionManifest[]; existingDevice: () => boolean; kante: unknown;
  onKanteMeta: (fn: () => void) => Disposer;
  device: { webgl: () => boolean; camera: () => boolean; secureContext: () => boolean };
  downloadAssets: (m: ExtensionManifest) => Promise<void>; attachAssets: (m: ExtensionManifest, signal: AbortSignal) => Promise<Disposer>;
}
interface Info { installed: boolean; enabled: boolean; status: string; note?: string }
interface Host {
  start(): Promise<void>; get(id: string): Info | null; isOn(id: string): boolean; install(id: string): Promise<void>;
  setEnabled(id: string, on: boolean): Promise<void>; retry(id: string): Promise<void>; uninstall(id: string): Promise<void>;
  linkOwner(hash: string): ExtensionManifest | null; kanteState(f: string): string; onChange(fn: () => void): Disposer;
  sync(): Promise<void>;
}
interface Slots {
  add(slot: string, item: unknown): Disposer; list(slot: string): { key?: string }[];
  onChange(slot: string, fn: () => void): Disposer; render(slot: string, call: (item: () => unknown) => unknown): unknown[];
  emit(slot: string, value: unknown): void; forget(slot: string): void;
}
const SRC = new URL('../src/extensions/', import.meta.url);
const { createHost, EXTENSIONS_KEY } = await import(new URL('host.ts', SRC).href) as { createHost: (deps: HostDeps) => Host; EXTENSIONS_KEY: { name: string } };
const { useBackend } = await import(new URL('../store.ts', SRC).href) as { useBackend: (b: Storage | null) => void };
const { SLOTS } = await import(new URL('slots.ts', SRC).href) as { SLOTS: Slots };

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));

class MemoryStorage {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const saved = (s: MemoryStorage) => JSON.parse(s.getItem(EXTENSIONS_KEY.name) || 'null');

/** A test add-on: it puts one chip into 'search.categories' and logs what happens to it. */
function addon(id: string, extra: Partial<ExtensionManifest> = {}, activate?: (ctx: ExtensionContext) => void | Promise<void>) {
  const log: string[] = [];
  let loads = 0;
  const mod: ExtensionModule = {
    activate: activate || ((ctx) => {
      log.push('activate');
      ctx.contribute('search.categories', { key: id, label: id, icon: { color: '', svg: '' } });
      ctx.onDispose(() => log.push('dispose 1'));
      ctx.onDispose(() => log.push('dispose 2'));
    }),
  };
  const manifest: ExtensionManifest = {
    id, name: id, summary: '', description: '', version: '1', icon: { path: '', color: '' },
    load: () => { loads++; return Promise.resolve(mod); }, ...extra,
  };
  return { manifest, log, mod, loads: () => loads };
}
const chips = (id: string) => SLOTS.list('search.categories').filter((c) => c.key === id).length;

interface Kante { base: string; ok: boolean; features: string[] }
/** A host, as a tab of the app opens it: what it keeps goes into `storage` (the same one for two tabs). */
function host(catalog: ExtensionManifest[], o: { storage?: Storage; existing?: boolean; kante?: Kante; webgl?: boolean; download?: () => Promise<void>;
  attach?: HostDeps['attachAssets'] } = {}) {
  const kante = o.kante || { base: 'https://engine.test', ok: true, features: [] };
  const meta = new Set<() => void>();
  useBackend(o.storage || new MemoryStorage());
  const deps: HostDeps = {
    catalog,
    existingDevice: () => !!o.existing,
    kante: { get base() { return kante.base; }, ok: () => kante.ok, has: (f: string) => kante.features.includes(f) },
    onKanteMeta: (fn) => { meta.add(fn); return () => meta.delete(fn); },
    device: { webgl: () => o.webgl !== false, camera: () => true, secureContext: () => true },
    downloadAssets: o.download || (() => Promise.resolve()),
    attachAssets: o.attach || (() => Promise.resolve(() => {})),
  };
  return { h: createHost(deps), meta: () => meta.forEach((fn) => fn()), kante };
}

console.log('a new device: nothing installed, and that is remembered');
{
  const a = addon('n1'), storage = new MemoryStorage();
  const { h } = host([a.manifest], { storage });
  await h.start();
  check(!h.get('n1')!.installed && h.get('n1')!.status === 'available', 'offered, not installed');
  check(a.loads() === 0, 'its code is not loaded');
  check(JSON.stringify(saved(storage)) === '{"v":1,"on":{}}', 'saved as an empty choice');
  const again = host([a.manifest], { storage, existing: true }).h;
  await again.start();
  check(!again.get('n1')!.installed, 'a later start (now a used device) keeps it uninstalled');
}

console.log('a device that used the app before: every add-on installed and on');
{
  const a = addon('u1'), b = addon('u2');
  const { h } = host([a.manifest, b.manifest], { existing: true });
  await h.start();
  check(h.isOn('u1') && h.isOn('u2'), 'both on');
  check(chips('u1') === 1 && chips('u2') === 1, 'each put its chip in');
  await h.uninstall('u1');
  await h.uninstall('u2');
}

console.log('Get, off, on, Remove');
{
  const a = addon('g1'), storage = new MemoryStorage();
  const { h } = host([a.manifest], { storage });
  await h.start();
  let changes = 0;
  h.onChange(() => changes++);
  await h.install('g1');
  check(h.isOn('g1') && chips('g1') === 1, 'Get: downloaded, installed and on');
  check(saved(storage).on.g1 === true, 'saved as on');
  check(changes >= 2, 'the page was told (downloading, starting, on)');
  await h.setEnabled('g1', false);
  check(chips('g1') === 0 && h.get('g1')!.status === 'off', 'off: its chip is gone');
  check(a.log.join() === 'activate,dispose 2,dispose 1', 'its disposers ran, last first');
  check(saved(storage).on.g1 === false, 'saved as installed, off');
  await h.setEnabled('g1', true);
  await h.setEnabled('g1', true);
  check(chips('g1') === 1, 'on again (twice): one chip, not two');
  await h.uninstall('g1');
  check(chips('g1') === 0 && !h.get('g1')!.installed, 'Remove: gone and not installed');
  check(!('g1' in saved(storage).on), 'forgotten in storage');
}

console.log('a download that fails');
{
  const a = addon('d1');
  const { h } = host([a.manifest], { download: () => Promise.reject(new Error('offline')) });
  await h.start();
  let threw = false;
  await h.install('d1').catch(() => { threw = true; });
  check(threw, 'Get says it failed');
  check(!h.get('d1')!.installed && h.get('d1')!.status === 'available', 'still available, not installed');
}

console.log('an add-on that fails as it starts');
{
  let fail = true;
  const a = addon('f1', {}, (ctx) => {
    ctx.contribute('search.categories', { key: 'f1', label: 'f1', icon: { color: '', svg: '' } });
    if (fail) throw new Error('broken');
  });
  const storage = new MemoryStorage();
  const { h } = host([a.manifest], { storage });
  await h.start();
  const log = console.error; console.error = () => {}; // (the host logs the failure)
  await h.install('f1');
  console.error = log;
  const s = h.get('f1')!;
  check(s.status === 'failed' && s.note === 'broken', 'failed, with why');
  check(chips('f1') === 0, 'what it had put in is taken out again');
  check(saved(storage).on.f1 === true, 'still installed and on (tried again at the next start)');
  fail = false;
  await h.retry('f1');
  check(h.isOn('f1') && chips('f1') === 1, 'Try again: on');
  await h.uninstall('f1');
}

console.log('switched off while it is still starting');
{
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  let aborted = false;
  const a = addon('s1', {}, async (ctx) => {
    await gate;
    aborted = ctx.signal.aborted;
    ctx.contribute('search.categories', { key: 's1', label: 's1', icon: { color: '', svg: '' } });
    ctx.onDispose(() => a.log.push('late dispose'));
  });
  const { h } = host([a.manifest]);
  await h.start();
  const installing = h.install('s1');
  await tick(); await tick();
  check(h.get('s1')!.status === 'starting', 'starting');
  const off = h.setEnabled('s1', false);
  release();
  await installing; await off;
  check(aborted, 'its signal was aborted');
  check(chips('s1') === 0, 'what it put in afterwards was taken out at once');
  check(a.log.includes('late dispose'), 'a disposer registered afterwards ran at once');
  check(h.get('s1')!.status === 'off', 'off');
  await h.uninstall('s1');
}

console.log('what the device must have');
{
  const a = addon('w1', { requires: { webgl: true } });
  const { h } = host([a.manifest], { webgl: false });
  await h.start();
  check(h.get('w1')!.status === 'unsupported' && /3D/.test(h.get('w1')!.note || ''), 'no WebGL: unsupported, and why');
  let threw = false;
  await h.install('w1').catch(() => { threw = true; });
  check(threw && !h.get('w1')!.installed && a.loads() === 0, 'it cannot be got (nothing downloaded)');
}

console.log('the Kante engine');
{
  const a = addon('k1', { kante: { needs: [{ feature: 'due', for: 'what is due' }], uses: [{ feature: 'formation', for: 'coaches' }] } });
  const off = host([a.manifest], { existing: true, kante: { base: '', ok: false, features: [] } }).h;
  await off.start();
  check(off.get('k1')!.status === 'blocked' && /switched off/.test(off.get('k1')!.note || ''), 'engine off: blocked');
  check(off.kanteState('formation') === 'off', 'a used feature: off');

  const t = host([a.manifest], { existing: true, kante: { base: 'https://engine.test', ok: false, features: [] } });
  await t.h.start();
  check(t.h.get('k1')!.status === 'waiting', 'no GetMeta yet: waiting');
  check(t.h.kanteState('due') === 'unknown', 'a feature: unknown');
  t.kante.ok = true; t.kante.features = ['formation'];
  t.meta(); await tick(); await tick();
  check(t.h.get('k1')!.status === 'blocked' && /what is due/.test(t.h.get('k1')!.note || ''), 'meta without the feature: blocked, naming it');
  t.kante.features = ['due', 'formation'];
  t.meta(); await tick(); await tick();
  check(t.h.isOn('k1'), 'meta with it: it starts by itself');
  check(t.h.kanteState('formation') === 'on', 'a used feature this engine has: on');
  await t.h.uninstall('k1');
}

console.log('two tabs');
{
  const a = addon('t1'), b = addon('t2'), storage = new MemoryStorage();
  const one = host([a.manifest, b.manifest], { storage, existing: true }).h, two = host([a.manifest, b.manifest], { storage, existing: true }).h;
  await one.start(); await two.start();
  await one.uninstall('t2');
  await two.setEnabled('t1', false);
  check(!('t2' in saved(storage).on) && saved(storage).on.t1 === false, 'a choice in one tab does not write over one made in the other');
  await two.sync();
  check(!two.get('t2')!.installed && two.get('t2')!.status === 'available', 'the other tab follows a removal (sync)');
  await one.uninstall('t1'); await two.sync();
}

console.log('switched off while it waits for the engine');
{
  const a = addon('q1', { kante: { needs: [{ feature: 'due', for: 'what is due' }] } });
  const t = host([a.manifest], { existing: true, kante: { base: 'https://engine.test', ok: false, features: [] } });
  await t.h.start();
  const off = t.h.setEnabled('q1', false);
  t.kante.ok = true; t.kante.features = ['due'];
  t.meta();
  await off; await tick(); await tick();
  check(!t.h.isOn('q1') && t.h.get('q1')!.status === 'off', 'the engine answering later does not start it');
  await t.h.uninstall('q1');
}

console.log('storage that throws (private mode)');
{
  const a = addon('p1');
  const broken = { getItem: () => { throw new Error('no'); }, setItem: () => { throw new Error('no'); }, removeItem: () => { throw new Error('no'); } };
  const { h } = host([a.manifest], { storage: broken });
  await h.start();
  await h.install('p1');
  check(h.isOn('p1'), 'Get still works for this visit');
  await h.uninstall('p1');
}

console.log('links and extension points');
{
  const a = addon('l1', { links: ['#event/'] });
  const { h } = host([a.manifest]);
  check(h.linkOwner('#event/abc')?.id === 'l1' && h.linkOwner('#settings') === null, 'a link finds the add-on that answers it');
  let heard = 0;
  const stop = SLOTS.onChange('journey.actions', () => heard++);
  const remove = SLOTS.add('journey.actions', () => { throw new Error('bad add-on'); });
  const keep = SLOTS.add('journey.actions', () => null);
  const log = console.error; console.error = () => {};
  const out = SLOTS.render('journey.actions', (fn) => fn());
  console.error = log;
  check(out.length === 0, 'an item that throws is left out, the others still run');
  remove(); remove(); keep();
  check(heard === 4, 'onChange heard each add and remove once (a second remove is nothing)');
  stop();

  // an event extension point: an add-on that starts later is told the last value at once, then every new one
  // (slots.ts keeps it for the page's life: forgotten first, so what ran before in this file does not count)
  SLOTS.forget('journey.planned');
  const early: unknown[] = [], late: unknown[] = [];
  const first = SLOTS.add('journey.planned', (v: unknown) => early.push(v));
  SLOTS.emit('journey.planned', { req: 1, steps: [] });
  SLOTS.emit('journey.planned', { req: 2, steps: [] });
  const second = SLOTS.add('journey.planned', (v: unknown) => late.push(v));
  check(early.length === 2 && late.length === 1 && (late[0] as { req: number }).req === 2, 'an item added later gets the last journey planned, once');
  SLOTS.emit('journey.planned', { req: 3, steps: [] });
  check(early.length === 3 && late.length === 2, 'then each new one, as the items added before');
  const before: unknown[] = [];
  const third = SLOTS.add('journey.actions', (() => { before.push(1); return null; }) as unknown);
  check(before.length === 0, 'a slot that is not an event calls nothing when an item is added');
  SLOTS.forget('journey.planned'); // the journey ended
  const after: unknown[] = [];
  const fourth = SLOTS.add('journey.planned', (v: unknown) => after.push(v));
  check(after.length === 0, 'after forget() (the journey ended) an item added later gets nothing');
  first(); second(); third(); fourth();
}

console.log('when the add-ons start (start-time.ts)');
{
  interface StartDeps {
    asked: boolean; firstView: Promise<void>; target: { addEventListener: (...a: never[]) => void; removeEventListener: (...a: never[]) => void };
    idle?: (fn: () => void, o: { timeout: number }) => void; setTimeout: (fn: () => void, ms: number) => unknown;
  }
  const { startWhen, askedFor, LATEST, IDLE_WAIT } = await import(new URL('start-time.ts', SRC).href) as {
    startWhen: (deps: StartDeps, begin: () => void) => void; askedFor: (hash: string, search: string, state: unknown) => boolean;
    LATEST: number; IDLE_WAIT: number;
  };
  /** A page of its own: its listeners, timers and idle callbacks, run when the test says so. */
  function page(asked = false, idle = true) {
    let drawn!: () => void;
    const firstView = new Promise<void>((r) => { drawn = r; });
    const listeners = new Map<string, () => void>(), timers: { fn: () => void; ms: number }[] = [], idles: { fn: () => void; timeout: number }[] = [];
    const target = new EventTarget();
    let begun = 0;
    startWhen({
      asked, firstView, target: {
        addEventListener: ((type: string, fn: () => void) => { listeners.set(type, fn); target.addEventListener(type, fn); }) as never,
        removeEventListener: ((type: string, fn: () => void) => { listeners.delete(type); target.removeEventListener(type, fn); }) as never,
      },
      idle: idle ? (fn, o) => { idles.push({ fn, timeout: o.timeout }); } : undefined,
      setTimeout: (fn, ms) => { timers.push({ fn, ms }); },
    }, () => begun++);
    return { drawn, listeners, timers, idles, target, begun: () => begun };
  }
  {
    const p = page(true);
    check(p.begun() === 1 && !p.listeners.size && !p.timers.length, 'asked for (a link): at once, nothing left waiting');
  }
  {
    const p = page();
    check(p.begun() === 0 && ['pointerdown', 'keydown', 'wheel', 'click', 'focusin'].every((t) => p.listeners.has(t)),
      'a plain visit waits, listening for the first touch, key, scroll, click or focus');
    await tick();
    check(p.begun() === 0 && !p.idles.length, 'not before the first map view');
    p.drawn(); await tick();
    check(p.idles.length === 1 && p.idles[0].timeout === IDLE_WAIT && p.begun() === 0, 'the first view drawn: once the page is idle');
    p.idles[0].fn();
    check(p.begun() === 1 && !p.listeners.size, 'idle: they start, the input listeners go');
    p.timers.forEach((t) => t.fn());
    check(p.begun() === 1, 'the latest-start timer later does nothing');
  }
  {
    const p = page();
    p.target.dispatchEvent(new Event('pointerdown'));
    check(p.begun() === 1 && !p.listeners.size, 'a touch before the first view starts them at once');
    p.drawn(); await tick(); p.idles.forEach((i) => i.fn());
    check(p.begun() === 1, 'and only once');
  }
  {
    const p = page(false, false);
    p.drawn(); await tick();
    const zero = p.timers.find((t) => t.ms === 0);
    check(!!zero, 'no requestIdleCallback (Safari): right after the first view');
    zero!.fn();
    check(p.begun() === 1, '…and they start');
  }
  {
    const p = page();
    const latest = p.timers.find((t) => t.ms === LATEST);
    latest!.fn();
    check(p.begun() === 1, 'a map that never draws: they start after LATEST all the same');
  }
  check(askedFor('#event/x', '', null) && askedFor('', '?walk=zurich-hb', null) && askedFor('', '', { layers: { pos: 1, layers: [{ k: 'plan' }] } }),
    'asked for: a hash, a query, a layer open before a reload');
  check(!askedFor('', '', null) && !askedFor('#', '?utm_source=x&fbclid=y', { layers: { pos: 0, layers: [] } }),
    'not asked for: a plain address, tracking parameters alone, an entry with nothing open');
}

console.log('the code and its assets come together; the assets go again when the code does not come');
{
  const order: string[] = [];
  let attached = 0, fail = true, loaded!: () => void;
  const attach: HostDeps['attachAssets'] = () => { order.push('assets asked'); attached++; return Promise.resolve(() => { attached--; }); };
  const a = addon('p1', { load: () => { order.push('code asked'); return fail ? Promise.reject(new Error('no code')) : new Promise((r) => { loaded = () => r(a.mod); }); } });
  const { h } = host([a.manifest], { existing: true, attach });
  await h.start();
  check(h.get('p1')!.status === 'failed' && h.get('p1')!.note === 'no code', 'the code failed: failed, with its own reason');
  check(attached === 0, 'its assets taken off again');
  fail = false;
  order.length = 0;
  const on = h.retry('p1');
  await new Promise((r) => setTimeout(r, 0));
  check(order.join(', ') === 'assets asked, code asked' && a.log.length === 0, 'both asked before either came, not yet activated');
  loaded();
  await on;
  check(h.isOn('p1') && attached === 1 && a.log[0] === 'activate', 'both in: activated, its assets on');
  await h.uninstall('p1');
  check(attached === 0, 'removed: its assets off');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
