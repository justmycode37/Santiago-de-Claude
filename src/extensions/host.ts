// The add-on host: which add-ons are installed and on (saved on the device), downloading them, starting them and
// switching them off again. It touches neither the page nor the network itself: what it needs of them comes in
// HostDeps (index.ts gives the page's; the tests their own), so Node runs it as it is (tools/test_extensions.mts).
// What it keeps goes through store.ts (the tests keep it in a stand-in there).
//
// An add-on's life:
//   available ──Get──▶ downloading ──▶ starting ──▶ on ◀──switch──▶ off
//                                         │                          │
//                                         ▼                          ▼
//                                      failed (Try again)         Remove ──▶ available
// and, before it starts: unsupported (the device lacks what it needs), waiting (for the Kante engine's GetMeta)
// or blocked (the engine is off, or lacks a feature the add-on needs). Installed and on stays saved through all of
// these: an add-on that waits or failed starts again at the next start-up, or as soon as what it waited for is there.
import { SLOTS } from './slots.ts';
import { defineKey, textKey } from '../store.ts';
import { EXTENSIONS as EXTENSIONS_NAME } from '../storage-names.ts';
import type { ExtensionContext, ExtensionManifest, ExtensionModule } from './api.ts';
import type { KANTE } from '../engine.ts';
import type { LAYERS } from '../layers.ts';

export type ExtensionStatus = 'available' | 'downloading' | 'starting' | 'on' | 'off' | 'unsupported' | 'waiting' | 'blocked' | 'failed';
/** An add-on as the Add-ons page shows it. */
export interface ExtensionInfo {
  manifest: ExtensionManifest;
  installed: boolean;
  enabled: boolean;
  status: ExtensionStatus;
  /** Why it is unsupported, waiting, blocked or failed. */
  note?: string;
}
/** A Kante feature an add-on uses, and whether this page's engine has it: on, missing, unknown (no GetMeta yet), off (no engine). */
export type KanteUseState = 'on' | 'missing' | 'unknown' | 'off';

/** What the host needs of the page (index.ts) or of a test. */
export interface HostDeps {
  catalog: ExtensionManifest[];
  /** A device from before the add-ons, with no choice kept yet (it keeps the features it had when they became
   *  add-ons); a new one starts with none. first-visit-rule.ts. */
  existingDevice: () => boolean;
  kante: typeof KANTE;
  /** `fn` is called whenever the engine's GetMeta answers; returns its remover. */
  onKanteMeta: (fn: () => void) => () => void;
  device: { webgl: () => boolean; camera: () => boolean; secureContext: () => boolean };
  /** Fetches an add-on's files besides its code ("Get"); throws when one did not come. */
  downloadAssets: (m: ExtensionManifest) => Promise<void>;
  /** Runs its scripts and links its styles before activate(); returns what unlinks the styles. */
  attachAssets: (m: ExtensionManifest, signal: AbortSignal) => Promise<() => void>;
  /** The layers over the map (src/layers.ts), for ctx.layer() and ctx.readAddress(). */
  layers: Pick<typeof LAYERS, 'kind' | 'drop' | 'readAddress'>;
}

interface Saved { v: 1; on: Record<string, boolean> }
/** The installed add-ons: { v: 1, on: { [id]: true | false } } (true = switched on); null: none saved yet (or not
 *  readable). Blocked storage (private mode): choices last for this visit. */
export const EXTENSIONS_KEY = defineKey<Saved | null>(EXTENSIONS_NAME, {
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

const message = (e: unknown) => (e instanceof Error ? e.message : String(e)) || 'It could not be started.';

export function createHost(deps: HostDeps) {
  const byId = new Map(deps.catalog.map((m) => [m.id, m]));
  const status = new Map<string, ExtensionStatus>();
  const notes = new Map<string, string>();
  /** Per add-on that is on or starting: how to switch it off again. */
  const live = new Map<string, { abort: AbortController; dispose: (() => void)[] }>();
  /** One change at a time per add-on (a Get, a switch, a Remove): each waits for the one before. */
  const queue = new Map<string, Promise<void>>();
  const listeners = new Set<() => void>();
  let saved: Saved = { v: 1, on: {} };
  let started = false;

  const changed = () => { for (const fn of [...listeners]) { try { fn(); } catch (e) { console.error(e); } } };
  const set = (id: string, s: ExtensionStatus, note?: string) => {
    status.set(id, s);
    if (note) notes.set(id, note); else notes.delete(id);
    changed();
  };
  const read = () => EXTENSIONS_KEY.get();
  /** Saves one add-on's choice (undefined: removed) into what is stored now, so a choice made in another tab since
   *  this one started is kept, not written over with this tab's copy. */
  function write(id?: string, value?: boolean) {
    const now = read();
    if (now) saved = { v: 1, on: { ...now.on } };
    if (id !== undefined) { if (value === undefined) delete saved.on[id]; else saved.on[id] = value; }
    EXTENSIONS_KEY.set(saved); // (blocked: this visit only)
  }
  const installed = (id: string) => id in saved.on;
  const enabled = (id: string) => saved.on[id] === true;

  /** What keeps an add-on from starting now, if anything: [status, why]. */
  function blocker(m: ExtensionManifest): [ExtensionStatus, string] | null {
    const r = m.requires || {};
    if (r.secureContext && !deps.device.secureContext()) return ['unsupported', 'Needs a secure (HTTPS) connection to the app.'];
    if (r.webgl && !deps.device.webgl()) return ['unsupported', 'This browser or device can’t draw 3D graphics.'];
    if (r.camera && !deps.device.camera()) {
      return ['unsupported', deps.device.secureContext() ? 'This browser has no camera access.' : 'Needs the camera, which browsers allow only over HTTPS.'];
    }
    const needs = (m.kante && m.kante.needs) || [];
    if (needs.length) {
      if (!deps.kante.base) return ['blocked', 'Needs the Kante engine, which is switched off for this page.'];
      if (!deps.kante.ok()) return ['waiting', 'Waiting for the Kante engine…'];
      const missing = needs.filter((n) => !deps.kante.has(n.feature));
      if (missing.length) return ['blocked', `This Kante engine can’t do ${missing.map((n) => n.for).join(', ')}.`];
    }
    return null;
  }

  function context(m: ExtensionManifest, abort: AbortController, dispose: (() => void)[]): ExtensionContext {
    const key = (k: string) => `ext:${m.id}:${k}`;
    // registered after it was switched off (an activate() still running): undone at once
    const keep = (fn: () => void) => { if (abort.signal.aborted) fn(); else dispose.push(fn); };
    return {
      manifest: m,
      signal: abort.signal,
      kante: deps.kante,
      contribute: (slot, item) => { if (!abort.signal.aborted) keep(SLOTS.add(slot, item)); },
      onDispose: keep,
      layer: (kind, spec) => {
        const l = deps.layers.kind(kind, spec);
        keep(() => deps.layers.drop(kind));
        return l;
      },
      readAddress: (rank, read) => { if (!abort.signal.aborted) keep(deps.layers.readAddress(rank, read)); },
      listen: (target, type, fn, options) => {
        if (abort.signal.aborted) return;
        target.addEventListener(type, fn, options);
        keep(() => target.removeEventListener(type, fn, options));
      },
      storage: {
        get: (k) => textKey(key(k)).get(),
        set: (k, v) => textKey(key(k)).set(v),
        remove: (k) => { textKey(key(k)).remove(); },
      },
      isOn: (id) => status.get(id) === 'on',
    };
  }

  function stop(id: string) {
    const l = live.get(id);
    if (!l) return;
    live.delete(id);
    l.abort.abort();
    for (const fn of l.dispose.splice(0).reverse()) {
      try { fn(); } catch (e) { console.error(`${id}: switching off`, e); }
    }
  }

  async function begin(m: ExtensionManifest) {
    if (live.has(m.id) || !installed(m.id) || !enabled(m.id)) return; // (switched off or removed while this waited)
    const block = blocker(m);
    if (block) { set(m.id, block[0], block[1]); return; }
    set(m.id, 'starting');
    const abort = new AbortController(), dispose: (() => void)[] = [];
    live.set(m.id, { abort, dispose });
    // the add-on's code and its assets (data scripts, styles) come together, not one after the other: the assets are
    // only data and looks, read when the add-on is activated, and are taken off again if the code does not come or it
    // was switched off meanwhile (data scripts stay run, as after switching off)
    const assets = deps.attachAssets(m, abort.signal);
    assets.catch(() => {}); // (its failure counts only once the code has come, as before)
    const takeOff = () => { assets.then((detach) => detach(), () => {}); };
    try {
      let mod: ExtensionModule;
      try { mod = await m.load(); } catch (e) { takeOff(); throw e; }
      if (abort.signal.aborted) { takeOff(); return; }
      const detach = await assets;
      if (abort.signal.aborted) { detach(); return; }
      dispose.push(detach);
      await mod.activate(context(m, abort, dispose));
      if (abort.signal.aborted) return; // switched off while it started: stop() has undone it
      set(m.id, 'on');
    } catch (e) {
      if (abort.signal.aborted) return; // switched off meanwhile: that is why, and stop() has undone it
      if (live.get(m.id)?.abort === abort) stop(m.id); // undo what it had registered before it failed
      console.error(`Add-on ${m.id}:`, e);
      set(m.id, 'failed', message(e));
    }
  }

  /** Runs `fn` after any change of this add-on still under way. */
  function serial(id: string, fn: () => Promise<void>): Promise<void> {
    const next = (queue.get(id) || Promise.resolve()).then(fn, fn);
    queue.set(id, next.catch(() => {}));
    return next;
  }

  function info(m: ExtensionManifest): ExtensionInfo {
    const inst = installed(m.id), on = enabled(m.id);
    let s = status.get(m.id) || (inst ? (on ? 'starting' : 'off') : 'available');
    let note = notes.get(m.id);
    // not installed: say now whether this device could have it
    if (!inst && s === 'available') {
      const b = blocker(m);
      if (b && b[0] === 'unsupported') { s = 'unsupported'; note = b[1]; }
    }
    return { manifest: m, installed: inst, enabled: on, status: s, note };
  }

  // the engine's GetMeta came: add-ons that waited for it (or for a feature) are looked at again
  deps.onKanteMeta(() => {
    if (!started) return;
    for (const m of deps.catalog) {
      const s = status.get(m.id);
      if (enabled(m.id) && !live.has(m.id) && (s === 'waiting' || s === 'blocked')) serial(m.id, () => begin(m));
    }
  });

  return {
    /** Reads what is saved (the first time on this device: everything for a device that used the app before, else
     *  nothing) and starts every add-on that is installed and on. Each one starts on its own: one that fails or
     *  waits holds none of the others up. */
    start(): Promise<void> {
      if (started) return Promise.resolve();
      started = true;
      const was = read();
      if (was) saved = was;
      else {
        saved = { v: 1, on: deps.existingDevice() ? Object.fromEntries(deps.catalog.map((m) => [m.id, true])) : {} };
        EXTENSIONS_KEY.set(saved); // also when empty: an add-on removed later stays removed (blocked: this visit only)
      }
      for (const m of deps.catalog) if (installed(m.id)) set(m.id, enabled(m.id) ? 'starting' : 'off');
      return Promise.all(deps.catalog.filter((m) => enabled(m.id)).map((m) => serial(m.id, () => begin(m)))).then(() => {});
    },
    list: (): ExtensionInfo[] => deps.catalog.map(info),
    get: (id: string): ExtensionInfo | null => (byId.has(id) ? info(byId.get(id)!) : null),
    /** Whether it is on and running now. */
    isOn: (id: string): boolean => status.get(id) === 'on',
    /** "Get": downloads its code and files, installs it and switches it on. Throws when the download failed. */
    install(id: string): Promise<void> {
      const m = byId.get(id);
      if (!m) return Promise.reject(new Error('No such add-on: ' + id));
      return serial(id, async () => {
        if (installed(id)) return;
        const b = blocker(m);
        if (b && b[0] === 'unsupported') { set(id, b[0], b[1]); throw new Error(b[1]); }
        set(id, 'downloading');
        try {
          await Promise.all([m.load(), deps.downloadAssets(m)]);
        } catch (e) {
          set(id, 'available');
          throw e;
        }
        write(id, true);
        await begin(m);
      });
    },
    /** Switches an installed add-on on or off (off: everything it added goes at once, no reload). */
    setEnabled(id: string, on: boolean): Promise<void> {
      const m = byId.get(id);
      if (!m) return Promise.reject(new Error('No such add-on: ' + id));
      // off takes effect at once, also while it is still starting (its signal is aborted, what it adds is undone)
      if (!on && installed(id)) stop(id);
      return serial(id, async () => {
        if (!installed(id)) return;
        write(id, on);
        if (on) await begin(m);
        else { stop(id); set(id, 'off'); }
      });
    },
    /** Tries an add-on that failed or is blocked again. */
    retry(id: string): Promise<void> {
      const m = byId.get(id);
      if (!m || !enabled(id)) return Promise.resolve();
      return serial(id, () => begin(m));
    },
    /** Switches it off and forgets it (what it saved of its own stays, e.g. trips kept for fare suggestions). */
    uninstall(id: string): Promise<void> {
      stop(id); // at once, as for off
      return serial(id, async () => {
        stop(id);
        write(id, undefined);
        set(id, 'available');
      });
    },
    /** Of the add-ons that answer this page address (manifest `links`), the first; null when none does. */
    linkOwner: (hash: string): ExtensionManifest | null => deps.catalog.find((m) => (m.links || []).some((p) => hash.startsWith(p))) || null,
    /** What is stored changed (another tab): each add-on follows it here, started, switched off or removed. */
    sync(): Promise<void> {
      const now = read();
      if (!started || !now) return Promise.resolve();
      saved = now;
      return Promise.all(deps.catalog.map((m) => serial(m.id, async () => {
        if (!installed(m.id)) { stop(m.id); if (status.get(m.id) !== 'available' && status.get(m.id) !== 'downloading') set(m.id, 'available'); }
        else if (!enabled(m.id)) { stop(m.id); if (status.get(m.id) !== 'off') set(m.id, 'off'); }
        else if (!live.has(m.id)) await begin(m);
      }))).then(() => {});
    },
    /** Whether a Kante feature an add-on uses is there on this page's engine. */
    kanteState(feature: string): KanteUseState {
      if (!deps.kante.base) return 'off';
      if (!deps.kante.ok()) return 'unknown';
      return deps.kante.has(feature) ? 'on' : 'missing';
    },
    /** `fn` is called after every change of an add-on's state; returns its remover. */
    onChange(fn: () => void): () => void {
      listeners.add(fn);
      return () => listeners.delete(fn);
    },
  };
}
