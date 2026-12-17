import { mk } from '../dom.ts';
import { SLOTS, type SlotMap, type SlotName } from './slots.ts';
import { defineKey, textKey } from '../store.ts';
import type { KANTE } from '../engine.ts';
import type { AddressLayers, LAYERS, Layer, LayerKind } from '../layers.ts';

export interface KanteUse { feature: string; for: string }
export interface ExtensionManifest {
  id: string;
  name: string;
  summary: string;
  description: string;
  version: string;
  icon: { path: string; color: string; ink?: string };
  requires?: { webgl?: boolean; camera?: boolean; secureContext?: boolean };
  kante?: { needs?: KanteUse[]; uses?: KanteUse[] };
  assets?: { scripts?: string[]; styles?: string[] };
  links?: string[];
  load: () => Promise<ExtensionModule>;
}
export interface ExtensionModule { activate: (ctx: ExtensionContext) => void | Promise<void> }
export interface ExtensionContext {
  readonly manifest: ExtensionManifest;
  readonly signal: AbortSignal;
  readonly kante: typeof KANTE;
  contribute<K extends SlotName>(slot: K, item: SlotMap[K]): void;
  onDispose(fn: () => void): void;
  layer(kind: string, spec: LayerKind): Layer;
  readAddress(rank: number, read: (url: URL) => AddressLayers): void;
  listen<T extends EventTarget>(target: T, type: string, fn: (e: Event) => void, options?: AddEventListenerOptions): void;
  readonly storage: { get(key: string): string | null; set(key: string, value: string): boolean; remove(key: string): void };
  isOn(id: string): boolean;
}
export type ExtensionStatus = 'available' | 'downloading' | 'starting' | 'on' | 'off' | 'unsupported' | 'waiting' | 'blocked' | 'failed';
export interface ExtensionInfo { manifest: ExtensionManifest; installed: boolean; enabled: boolean; status: ExtensionStatus; note?: string }
export type KanteUseState = 'on' | 'missing' | 'unknown' | 'off';
export interface HostDeps {
  catalog: ExtensionManifest[];
  existingDevice: () => boolean;
  kante: typeof KANTE;
  onKanteMeta: (fn: () => void) => () => void;
  device: { webgl: () => boolean; camera: () => boolean; secureContext: () => boolean };
  downloadAssets: (m: ExtensionManifest) => Promise<void>;
  attachAssets: (m: ExtensionManifest, signal: AbortSignal) => Promise<() => void>;
  layers: Pick<typeof LAYERS, 'kind' | 'drop' | 'readAddress'>;
}

type Icon = ExtensionManifest['icon'];
const SVG_NS = 'http://www.w3.org/2000/svg';
let uid = 0;

/** Sets (or removes when null) HTML/SVG attributes and returns the element. */
export function attrs<T extends Element>(el: T, map: Record<string, string | null | undefined>): T {
  for (const [k, v] of Object.entries(map)) {
    if (v == null) el.removeAttribute(k);
    else el.setAttribute(k, v);
  }
  return el;
}

function svgEl(path: string, cls?: string): SVGSVGElement {
  const svg = attrs(document.createElementNS(SVG_NS, 'svg'), { viewBox: '0 0 24 24', ...(cls ? { class: cls, 'aria-hidden': 'true' } : {}) });
  svg.append(attrs(document.createElementNS(SVG_NS, 'path'), { d: path }));
  return svg;
}

export function setIcon(icon: Icon): HTMLElement {
  const ic = attrs(mk('span', 'set-ic'), { 'aria-hidden': 'true' });
  ic.style.setProperty('--c', icon.color);
  if (icon.ink) ic.style.setProperty('--f', icon.ink);
  ic.append(svgEl(icon.path));
  return ic;
}

function rowText(title: string, note?: string) {
  const n = ++uid, box = mk('span', 'set-text');
  const b = Object.assign(mk('b', undefined, title), { id: `extSetT${n}` });
  const small = note ? Object.assign(mk('small', undefined, note), { id: `extSetD${n}` }) : null;
  box.append(b, ...(small ? [small] : []));
  return { box, titleId: b.id, noteId: small?.id ?? null };
}

export function switchRow(o: { setting?: string; id?: string; title: string; note?: string; icon?: Icon }): HTMLLabelElement {
  const row = mk('label', 'set-row'), t = rowText(o.title, o.note);
  const input = attrs(Object.assign(mk('input', 'switch'), { type: 'checkbox' }), {
    role: 'switch', 'aria-labelledby': t.titleId, ...(t.noteId ? { 'aria-describedby': t.noteId } : {}),
  });
  if (o.setting) input.dataset.setting = o.setting;
  if (o.id) input.id = o.id;
  row.append(...(o.icon ? [setIcon(o.icon)] : []), t.box, input);
  return row;
}

export function navRow(o: { title: string; note?: string; onClick: () => void }): { row: HTMLButtonElement; note: HTMLElement | null } {
  const row = attrs(Object.assign(mk('button', 'set-row set-nav'), { type: 'button' }), { 'aria-haspopup': 'dialog' });
  const t = rowText(o.title, o.note ?? ' ');
  row.append(t.box, svgEl('M9 5l7 7-7 7', 'set-chev'));
  row.addEventListener('click', o.onClick);
  return { row, note: t.box.querySelector('small') };
}

export function section(o: { title: string; rows: HTMLElement[]; notes?: string[] }): HTMLElement {
  const box = mk('div'), head = Object.assign(mk('h2', 'set-head', o.title), { id: `extSetH${++uid}` });
  const group = attrs(mk('div', 'set-group'), { role: 'group', 'aria-labelledby': head.id });
  group.append(...o.rows);
  box.append(head, group, ...(o.notes || []).map((n) => mk('p', 'set-foot', n)));
  return box;
}

interface Saved { v: 1; on: Record<string, boolean> }
export const EXTENSIONS_KEY = defineKey<Saved | null>('app-extensions', {
  parse(raw) {
    const v = JSON.parse(raw || 'null');
    if (!v || v.v !== 1 || !v.on || typeof v.on !== 'object') return undefined;
    const on: Record<string, boolean> = {};
    for (const [k, x] of Object.entries(v.on)) if (typeof x === 'boolean') on[k] = x;
    return { v: 1, on };
  },
  serialize: (saved) => JSON.stringify(saved),
  default: () => null,
});

const errMsg = (e: unknown) => (e instanceof Error ? e.message : String(e)) || 'It could not be started.';

export function createHost(deps: HostDeps) {
  const byId = new Map(deps.catalog.map((m) => [m.id, m]));
  const status = new Map<string, ExtensionStatus>(), notes = new Map<string, string>();
  const live = new Map<string, { abort: AbortController; dispose: (() => void)[] }>();
  const queue = new Map<string, Promise<void>>(), listeners = new Set<() => void>();
  let saved: Saved = { v: 1, on: {} }, started = false;

  const changed = () => { for (const fn of [...listeners]) try { fn(); } catch (e) { console.error(e); } };
  const set = (id: string, s: ExtensionStatus, note?: string) => {
    status.set(id, s);
    if (note) notes.set(id, note); else notes.delete(id);
    changed();
  };
  const write = (id?: string, value?: boolean) => {
    const now = EXTENSIONS_KEY.get();
    if (now) saved = { v: 1, on: { ...now.on } };
    if (id !== undefined) { if (value === undefined) delete saved.on[id]; else saved.on[id] = value; }
    EXTENSIONS_KEY.set(saved);
  };
  const installed = (id: string) => id in saved.on, enabled = (id: string) => saved.on[id] === true;

  function blocker(m: ExtensionManifest): [ExtensionStatus, string] | null {
    const r = m.requires || {};
    if (r.secureContext && !deps.device.secureContext()) return ['unsupported', 'Needs a secure (HTTPS) connection to the app.'];
    if (r.webgl && !deps.device.webgl()) return ['unsupported', 'This browser or device can’t draw 3D graphics.'];
    if (r.camera && !deps.device.camera()) {
      return ['unsupported', deps.device.secureContext() ? 'This browser has no camera access.' : 'Needs the camera, which browsers allow only over HTTPS.'];
    }
    const needs = m.kante?.needs || [];
    if (!needs.length) return null;
    if (!deps.kante.base) return ['blocked', 'Needs the Kante engine, which is switched off for this page.'];
    if (!deps.kante.ok()) return ['waiting', 'Waiting for the Kante engine…'];
    const missing = needs.filter((n) => !deps.kante.has(n.feature));
    return missing.length ? ['blocked', `This Kante engine can’t do ${missing.map((n) => n.for).join(', ')}.`] : null;
  }

  function context(m: ExtensionManifest, abort: AbortController, dispose: (() => void)[]): ExtensionContext {
    const key = (k: string) => `ext:${m.id}:${k}`;
    const keep = (fn: () => void) => { if (abort.signal.aborted) fn(); else dispose.push(fn); };
    return {
      manifest: m, signal: abort.signal, kante: deps.kante, onDispose: keep,
      contribute: (slot, item) => { if (!abort.signal.aborted) keep(SLOTS.add(slot, item)); },
      layer: (kind, spec) => { const l = deps.layers.kind(kind, spec); keep(() => deps.layers.drop(kind)); return l; },
      readAddress: (rank, read) => { if (!abort.signal.aborted) keep(deps.layers.readAddress(rank, read)); },
      listen: (target, type, fn, options) => {
        if (abort.signal.aborted) return;
        target.addEventListener(type, fn, options);
        keep(() => target.removeEventListener(type, fn, options));
      },
      storage: { get: (k) => textKey(key(k)).get(), set: (k, v) => textKey(key(k)).set(v), remove: (k) => { textKey(key(k)).remove(); } },
      isOn: (id) => status.get(id) === 'on',
    };
  }

  function stop(id: string) {
    const l = live.get(id);
    if (!l) return;
    live.delete(id);
    l.abort.abort();
    for (const fn of l.dispose.splice(0).reverse()) try { fn(); } catch (e) { console.error(`${id}: switching off`, e); }
  }

  async function begin(m: ExtensionManifest) {
    if (live.has(m.id) || !installed(m.id) || !enabled(m.id)) return;
    const block = blocker(m);
    if (block) { set(m.id, block[0], block[1]); return; }
    set(m.id, 'starting');
    const abort = new AbortController(), dispose: (() => void)[] = [];
    live.set(m.id, { abort, dispose });
    const assets = deps.attachAssets(m, abort.signal);
    assets.catch(() => {});
    const takeOff = () => { assets.then((detach) => detach(), () => {}); };
    try {
      let mod: ExtensionModule;
      try { mod = await m.load(); } catch (e) { takeOff(); throw e; }
      if (abort.signal.aborted) { takeOff(); return; }
      const detach = await assets;
      if (abort.signal.aborted) { detach(); return; }
      dispose.push(detach);
      await mod.activate(context(m, abort, dispose));
      if (!abort.signal.aborted) set(m.id, 'on');
    } catch (e) {
      if (abort.signal.aborted) return;
      if (live.get(m.id)?.abort === abort) stop(m.id);
      console.error(`Add-on ${m.id}:`, e);
      set(m.id, 'failed', errMsg(e));
    }
  }

  const serial = (id: string, fn: () => Promise<void>): Promise<void> => {
    const next = (queue.get(id) || Promise.resolve()).then(fn, fn);
    queue.set(id, next.catch(() => {}));
    return next;
  };

  function info(m: ExtensionManifest): ExtensionInfo {
    const inst = installed(m.id), on = enabled(m.id);
    let s = status.get(m.id) || (inst ? (on ? 'starting' : 'off') : 'available'), note = notes.get(m.id);
    if (!inst && s === 'available') {
      const b = blocker(m);
      if (b && b[0] === 'unsupported') [s, note] = b;
    }
    return { manifest: m, installed: inst, enabled: on, status: s, note };
  }

  deps.onKanteMeta(() => {
    if (!started) return;
    for (const m of deps.catalog) {
      const s = status.get(m.id);
      if (enabled(m.id) && !live.has(m.id) && (s === 'waiting' || s === 'blocked')) serial(m.id, () => begin(m));
    }
  });

  return {
    start(): Promise<void> {
      if (started) return Promise.resolve();
      started = true;
      const was = EXTENSIONS_KEY.get();
      if (was) saved = was;
      else {
        saved = { v: 1, on: deps.existingDevice() ? Object.fromEntries(deps.catalog.map((m) => [m.id, true])) : {} };
        EXTENSIONS_KEY.set(saved);
      }
      for (const m of deps.catalog) if (installed(m.id)) set(m.id, enabled(m.id) ? 'starting' : 'off');
      return Promise.all(deps.catalog.filter((m) => enabled(m.id)).map((m) => serial(m.id, () => begin(m)))).then(() => {});
    },
    list: (): ExtensionInfo[] => deps.catalog.map(info),
    get: (id: string): ExtensionInfo | null => (byId.has(id) ? info(byId.get(id)!) : null),
    isOn: (id: string): boolean => status.get(id) === 'on',
    install(id: string): Promise<void> {
      const m = byId.get(id);
      if (!m) return Promise.reject(new Error('No such add-on: ' + id));
      return serial(id, async () => {
        if (installed(id)) return;
        const b = blocker(m);
        if (b && b[0] === 'unsupported') { set(id, b[0], b[1]); throw new Error(b[1]); }
        set(id, 'downloading');
        try { await Promise.all([m.load(), deps.downloadAssets(m)]); } catch (e) { set(id, 'available'); throw e; }
        write(id, true);
        await begin(m);
      });
    },
    setEnabled(id: string, on: boolean): Promise<void> {
      const m = byId.get(id);
      if (!m) return Promise.reject(new Error('No such add-on: ' + id));
      if (!on && installed(id)) stop(id);
      return serial(id, async () => {
        if (!installed(id)) return;
        write(id, on);
        if (on) await begin(m); else { stop(id); set(id, 'off'); }
      });
    },
    retry(id: string): Promise<void> {
      const m = byId.get(id);
      return !m || !enabled(id) ? Promise.resolve() : serial(id, () => begin(m));
    },
    uninstall(id: string): Promise<void> {
      stop(id);
      return serial(id, async () => { stop(id); write(id, undefined); set(id, 'available'); });
    },
    linkOwner: (hash: string): ExtensionManifest | null => deps.catalog.find((m) => (m.links || []).some((p) => hash.startsWith(p))) || null,
    sync(): Promise<void> {
      const now = EXTENSIONS_KEY.get();
      if (!started || !now) return Promise.resolve();
      saved = now;
      return Promise.all(deps.catalog.map((m) => serial(m.id, async () => {
        if (!installed(m.id)) { stop(m.id); if (status.get(m.id) !== 'available' && status.get(m.id) !== 'downloading') set(m.id, 'available'); }
        else if (!enabled(m.id)) { stop(m.id); if (status.get(m.id) !== 'off') set(m.id, 'off'); }
        else if (!live.has(m.id)) await begin(m);
      }))).then(() => {});
    },
    kanteState: (feature: string): KanteUseState => !deps.kante.base ? 'off' : !deps.kante.ok() ? 'unknown' : deps.kante.has(feature) ? 'on' : 'missing',
    onChange(fn: () => void): () => void { listeners.add(fn); return () => listeners.delete(fn); },
  };
}
