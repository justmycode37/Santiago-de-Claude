import { mk } from '../dom.ts';
import { SLOTS, type SlotMap, type SlotName } from './slots.ts';
import { defineKey, textKey } from '../store.ts';
import { LoadError } from '../lazy.ts';
import type { KANTE } from '../engine.ts';
import type { AddressLayers, LAYERS, Layer, LayerKind } from '../layers.ts';
export interface KanteUse {
  feature: string;
  for: string;
}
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
export interface ExtensionModule {
  activate: (ctx: ExtensionContext) => void | Promise<void>;
}
export interface ExtensionContext {
  readonly manifest: ExtensionManifest;
  readonly signal: AbortSignal;
  readonly kante: typeof KANTE;
  contribute<K extends SlotName>(slot: K, item: SlotMap[K]): void;
  onDispose(fn: () => void): void;
  layer(kind: string, spec: LayerKind): Layer;
  readAddress(rank: number, read: (url: URL) => AddressLayers): void;
  listen<T extends EventTarget>(
    target: T,
    type: string,
    fn: (e: Event) => void,
    options?: AddEventListenerOptions,
  ): void;
  readonly storage: {
    get(key: string): string | null;
    set(key: string, value: string): boolean;
    remove(key: string): void;
  };
  isOn(id: string): boolean;
}
export type ExtensionStatus =
  'available' | 'downloading' | 'starting' | 'on' | 'off' | 'unsupported' | 'waiting' | 'blocked' | 'failed';
export interface ExtensionInfo {
  manifest: ExtensionManifest;
  installed: boolean;
  enabled: boolean;
  status: ExtensionStatus;
  note?: string;
}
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
export const attrs = <T extends Element>(el: T, map: Record<string, string | null | undefined>): T => (
  Object.entries(map).forEach(([k, v]) => (v == null ? el.removeAttribute(k) : el.setAttribute(k, v))), el
);
export function hashId(url: URL, prefix: string): string {
  try {
    return url.hash.startsWith(prefix) ? decodeURIComponent(url.hash.slice(prefix.length)) : '';
  } catch {
    return '';
  }
}
export function mapOn(
  ctx: ExtensionContext,
  m: maplibregl.Map,
  bindings: readonly (readonly [string, () => void] | readonly [string, string, () => void])[],
): void {
  const bind = (on: boolean) => bindings.forEach((b) => (m[on ? 'on' : 'off'] as (...args: unknown[]) => void)(...b));
  bind(true);
  ctx.onDispose(() => bind(false));
}
export function dropMap(m: maplibregl.Map, layers: readonly string[], sources: readonly string[]): void {
  try {
    for (const id of [...layers].reverse()) if (m.getLayer(id)) m.removeLayer(id);
    for (const id of sources) if (m.getSource(id)) m.removeSource(id);
  } catch {}
}
const append = <T extends Element>(el: T, ...kids: (Node | string | false | null | undefined)[]): T => (
  el.append(...kids.filter((k): k is Node | string => !!k)), el
);
const svgEl = (path: string, cls?: string): SVGSVGElement =>
  append(
    attrs(document.createElementNS(SVG_NS, 'svg'), {
      viewBox: '0 0 24 24',
      ...(cls ? { class: cls, 'aria-hidden': 'true' } : {}),
    }),
    attrs(document.createElementNS(SVG_NS, 'path'), { d: path }),
  );
export function setIcon(icon: Icon): HTMLElement {
  const ic = append(attrs(mk('span', 'set-ic'), { 'aria-hidden': 'true' }), svgEl(icon.path));
  ic.style.setProperty('--c', icon.color);
  if (icon.ink) ic.style.setProperty('--f', icon.ink);
  return ic;
}
function rowText(title: string, note?: string) {
  const n = ++uid,
    b = Object.assign(mk('b', undefined, title), { id: `extSetT${n}` });
  const small = note ? Object.assign(mk('small', undefined, note), { id: `extSetD${n}` }) : null;
  return { box: append(mk('span', 'set-text'), b, small), titleId: b.id, noteId: small?.id ?? null };
}
export function switchRow(o: {
  setting?: string;
  id?: string;
  title: string;
  note?: string;
  icon?: Icon;
}): HTMLLabelElement {
  const t = rowText(o.title, o.note),
    input = attrs(Object.assign(mk('input', 'switch'), { type: 'checkbox', ...(o.id ? { id: o.id } : {}) }), {
      role: 'switch',
      'aria-labelledby': t.titleId,
      ...(t.noteId ? { 'aria-describedby': t.noteId } : {}),
    });
  if (o.setting) input.dataset.setting = o.setting;
  return append(mk('label', 'set-row'), o.icon && setIcon(o.icon), t.box, input);
}
export function navRow(o: { title: string; note?: string; onClick: () => void }): {
  row: HTMLButtonElement;
  note: HTMLElement | null;
} {
  const t = rowText(o.title, o.note ?? ' ');
  const row = append(
    attrs(Object.assign(mk('button', 'set-row set-nav'), { type: 'button' }), { 'aria-haspopup': 'dialog' }),
    t.box,
    svgEl('M9 5l7 7-7 7', 'set-chev'),
  );
  row.addEventListener('click', o.onClick);
  return { row, note: t.box.querySelector('small') };
}
export function section(o: { title: string; rows: HTMLElement[]; notes?: string[] }): HTMLElement {
  const head = Object.assign(mk('h2', 'set-head', o.title), { id: `extSetH${++uid}` });
  const group = append(attrs(mk('div', 'set-group'), { role: 'group', 'aria-labelledby': head.id }), ...o.rows);
  return append(mk('div'), head, group, ...(o.notes || []).map((n) => mk('p', 'set-foot', n)));
}
interface Saved {
  v: 1;
  on: Record<string, boolean>;
}
export const EXTENSIONS_KEY = defineKey<Saved | null>('app-extensions', {
  parse: (raw) =>
    ((v) =>
      v?.v === 1 && v.on && typeof v.on === 'object'
        ? {
            v: 1,
            on: Object.fromEntries(Object.entries(v.on).filter(([, x]) => typeof x === 'boolean')) as Record<
              string,
              boolean
            >,
          }
        : undefined)(JSON.parse(raw || 'null')),
  serialize: JSON.stringify,
  default: () => null,
});
export function createHost(deps: HostDeps) {
  const byId = new Map(deps.catalog.map((m) => [m.id, m])),
    state = new Map<string, { s: ExtensionStatus; note?: string; offline?: boolean }>();
  const live = new Map<string, { abort: AbortController; dispose: (() => void)[] }>(),
    queue = new Map<string, Promise<void>>(),
    listeners = new Set<() => void>();
  let saved: Saved = { v: 1, on: {} },
    started = false;
  const st = (id: string) => state.get(id)?.s,
    installed = (id: string) => id in saved.on,
    enabled = (id: string) => saved.on[id] === true;
  const set = (id: string, s: ExtensionStatus, note?: string, offline?: boolean) => {
    state.set(id, { s, note, offline });
    for (const fn of [...listeners])
      try {
        fn();
      } catch (e) {
        console.error(e);
      }
  };
  const write = (id: string, value?: boolean) => {
    saved = { v: 1, on: { ...(EXTENSIONS_KEY.get() ?? saved).on } };
    value === undefined ? delete saved.on[id] : (saved.on[id] = value);
    EXTENSIONS_KEY.set(saved);
  };
  const serial = (id: string, fn: () => Promise<void>) =>
    ((next) => (
      queue.set(
        id,
        next.catch(() => {}),
      ),
      next
    ))((queue.get(id) || Promise.resolve()).then(fn, fn));
  const withManifest = (id: string, fn: (m: ExtensionManifest) => Promise<void>) =>
    byId.has(id) ? fn(byId.get(id)!) : Promise.reject(new Error('No such add-on: ' + id));
  function blocker(m: ExtensionManifest): [ExtensionStatus, string] | null {
    const r = m.requires || {},
      { device, kante } = deps,
      needs = m.kante?.needs || [];
    if (r.secureContext && !device.secureContext())
      return ['unsupported', 'Needs a secure (HTTPS) connection to the app.'];
    if (r.webgl && !device.webgl()) return ['unsupported', 'This browser or device can’t draw 3D graphics.'];
    if (r.camera && !device.camera())
      return [
        'unsupported',
        device.secureContext()
          ? 'This browser has no camera access.'
          : 'Needs the camera, which browsers allow only over HTTPS.',
      ];
    if (!needs.length) return null;
    if (!kante.base) return ['blocked', 'Needs the Kante engine, which is switched off for this page.'];
    if (!kante.ok()) return ['waiting', 'Waiting for the Kante engine…'];
    const missing = needs.filter((n) => !kante.has(n.feature));
    return missing.length ? ['blocked', `This Kante engine can’t do ${missing.map((n) => n.for).join(', ')}.`] : null;
  }
  function stop(id: string) {
    const l = live.get(id);
    if (!l) return;
    live.delete(id);
    l.abort.abort();
    for (const fn of l.dispose.splice(0).reverse())
      try {
        fn();
      } catch (e) {
        console.error(`${id}: switching off`, e);
      }
  }
  async function begin(m: ExtensionManifest) {
    if (live.has(m.id) || !enabled(m.id)) return;
    const block = blocker(m);
    if (block) return set(m.id, block[0], block[1]);
    set(m.id, 'starting');
    const abort = new AbortController(),
      dispose: (() => void)[] = [],
      aborted = () => abort.signal.aborted;
    const keep = (fn: () => void) => (aborted() ? fn() : void dispose.push(fn));
    const tk = (k: string) => textKey(`ext:${m.id}:${k}`),
      assets = deps.attachAssets(m, abort.signal);
    live.set(m.id, { abort, dispose });
    assets.catch(() => {});
    dispose.push(
      () =>
        void assets.then(
          (d) => d(),
          () => {},
        ),
    );
    try {
      const mod = await m.load();
      await assets;
      if (aborted()) return;
      await mod.activate({
        manifest: m,
        signal: abort.signal,
        kante: deps.kante,
        onDispose: keep,
        isOn: (id) => st(id) === 'on',
        contribute: (slot, item) => {
          if (!aborted()) keep(SLOTS.add(slot, item));
        },
        layer: (kind, spec) => (keep(() => deps.layers.drop(kind)), deps.layers.kind(kind, spec)),
        readAddress: (rank, read) => {
          if (!aborted()) keep(deps.layers.readAddress(rank, read));
        },
        listen: (target, type, fn, opts) => {
          if (aborted()) return;
          target.addEventListener(type, fn, opts);
          keep(() => target.removeEventListener(type, fn, opts));
        },
        storage: { get: (k) => tk(k).get(), set: (k, v) => tk(k).set(v), remove: (k) => void tk(k).remove() },
      });
      if (!aborted()) set(m.id, 'on');
    } catch (e) {
      if (aborted()) return;
      if (live.get(m.id)?.abort === abort) stop(m.id);
      console.error(`Add-on ${m.id}:`, e);
      set(
        m.id,
        'failed',
        (e instanceof Error ? e.message : String(e)) || 'It could not be started.',
        e instanceof LoadError && e.failure === 'offline',
      );
    }
  }
  async function apply(m: ExtensionManifest) {
    if (!installed(m.id) || !enabled(m.id)) {
      stop(m.id);
      const want = installed(m.id) ? 'off' : 'available';
      if (st(m.id) !== want && (want === 'off' || st(m.id) !== 'downloading')) set(m.id, want);
    } else if (!live.has(m.id)) await begin(m);
  }
  function info(m: ExtensionManifest): ExtensionInfo {
    const inst = installed(m.id),
      on = enabled(m.id),
      cur = state.get(m.id),
      s = cur?.s || (inst ? (on ? 'starting' : 'off') : 'available');
    const b = !inst && s === 'available' ? blocker(m) : null;
    return {
      manifest: m,
      installed: inst,
      enabled: on,
      status: b?.[0] === 'unsupported' ? b[0] : s,
      note: b?.[0] === 'unsupported' ? b[1] : cur?.note,
    };
  }
  const runAll = (ms: ExtensionManifest[], fn: (m: ExtensionManifest) => Promise<void>) =>
    Promise.all(ms.map((m) => serial(m.id, () => fn(m)))).then(() => {});
  deps.onKanteMeta(
    () =>
      started &&
      deps.catalog.forEach(
        (m) =>
          enabled(m.id) &&
          !live.has(m.id) &&
          (st(m.id) === 'waiting' || st(m.id) === 'blocked') &&
          serial(m.id, () => begin(m)),
      ),
  );
  return {
    start(): Promise<void> {
      if (started) return Promise.resolve();
      started = true;
      const was = EXTENSIONS_KEY.get();
      saved = was ?? {
        v: 1,
        on: deps.existingDevice() ? Object.fromEntries(deps.catalog.map((m) => [m.id, true])) : {},
      };
      if (!was) EXTENSIONS_KEY.set(saved);
      for (const m of deps.catalog) if (installed(m.id)) set(m.id, enabled(m.id) ? 'starting' : 'off');
      return runAll(
        deps.catalog.filter((m) => enabled(m.id)),
        begin,
      );
    },
    list: (): ExtensionInfo[] => deps.catalog.map(info),
    get: (id: string): ExtensionInfo | null => (byId.has(id) ? info(byId.get(id)!) : null),
    isOn: (id: string): boolean => st(id) === 'on',
    install: (id: string) =>
      withManifest(id, (m) =>
        serial(id, async () => {
          if (installed(id)) return;
          const b = blocker(m);
          if (b?.[0] === 'unsupported') {
            set(id, b[0], b[1]);
            throw new Error(b[1]);
          }
          set(id, 'downloading');
          try {
            await Promise.all([m.load(), deps.downloadAssets(m)]);
          } catch (e) {
            set(id, 'available');
            throw e;
          }
          write(id, true);
          await begin(m);
        }),
      ),
    setEnabled: (id: string, on: boolean) =>
      withManifest(id, (m) => {
        if (!on && installed(id)) stop(id);
        return serial(id, async () => {
          if (!installed(id)) return;
          write(id, on);
          await apply(m);
        });
      }),
    retry: (id: string) => (byId.has(id) && enabled(id) ? serial(id, () => begin(byId.get(id)!)) : Promise.resolve()),
    /** The connection is back: starts what failed for lack of one (asked after a start still under way, which may yet fail so). */
    online: (): Promise<void> =>
      runAll(deps.catalog, async (m) => {
        if (state.get(m.id)?.offline) await begin(m);
      }),
    uninstall: (id: string) => (
      stop(id),
      serial(id, async () => {
        stop(id);
        write(id);
        set(id, 'available');
      })
    ),
    linkOwner: (hash: string): ExtensionManifest | null =>
      deps.catalog.find((m) => m.links?.some((p) => hash.startsWith(p))) || null,
    sync: (): Promise<void> =>
      ((now) => (!started || !now ? Promise.resolve() : runAll(deps.catalog, ((saved = now), apply))))(
        EXTENSIONS_KEY.get(),
      ),
    kanteState: (f: string): KanteUseState =>
      !deps.kante.base ? 'off' : !deps.kante.ok() ? 'unknown' : deps.kante.has(f) ? 'on' : 'missing',
    onChange: (fn: () => void): (() => void) => (listeners.add(fn), () => listeners.delete(fn)),
  };
}
