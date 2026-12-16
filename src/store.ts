// What the app keeps in the browser (localStorage, sessionStorage) goes through here. A module defines each of its
// keys once (defineKey, or one of the helpers below): the name, how the stored text is read and checked, and what
// the key gives when nothing valid is kept. It then reads, writes, removes and watches the key through that object,
// and exports it when another module needs it too. docs/storage.md lists every key.
//
// Reading never throws: storage that is blocked (a private window, a sandboxed frame), full, or holding something
// else gives the default, and a write that cannot be made returns false (the module then keeps the value for this
// visit only). onChange() hears every change of a key: one made in this tab through its object, and one made in
// another tab of the app (the browser's 'storage' event), told apart by its argument.
//
// The <head> scripts (src/inline/) read their few keys before any module has loaded: they read the raw values
// themselves, with the names of storage-names.ts. IndexedDB (the ghost mesh cache) is not kept here.
// This module does nothing as it loads and needs no page: Node runs it in the tests, which keep the values in a
// stand-in of their own (useBackend).

/** Where values are kept: localStorage or sessionStorage, or a stand-in in the tests. */
export interface Backend {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}
/** localStorage (kept on the device) or sessionStorage (kept for the tab). */
export type Area = 'local' | 'session';
/** Called after a key changed: `elsewhere` when another tab changed it. */
export type KeyListener = (elsewhere: boolean) => void;

/** A key of the store, as its module defined it. */
export interface Key<T> {
  readonly name: string;
  readonly area: Area;
  /** The value kept; the default when there is none, it cannot be read or it is not valid. */
  get(): T;
  /** Keeps `value` (one that is kept as nothing removes the key). Returns whether it could be kept. */
  set(value: T): boolean;
  /** Removes the key. Returns whether that could be done. */
  remove(): boolean;
  /** `fn` is called after every change of the key, here or in another tab. Returns what stops it. */
  onChange(fn: KeyListener): () => void;
}
/** How a key is kept. */
export interface KeySpec<T> {
  /** 'local' (the default) or 'session'. */
  area?: Area;
  /** The stored text as a value; undefined (or a throw) when it is not valid, and get() gives the default. */
  parse(raw: string): T | undefined;
  /** The value as the text to store; null: nothing is kept (the key is removed). */
  serialize(value: T): string | null;
  /** What get() gives when nothing valid is kept (a new value each time). */
  default(): T;
  /** Settings › Reset all settings removes it (resetKeys()). */
  resets?: boolean;
}

// ---- Where: the browser's storage, or the tests' stand-in ----
const standIns = new Map<Area, Backend | null>();
/** Tests: keep the values of `area` in `backend` instead of the browser's storage; null: none at all (as when it is
 *  blocked); undefined: the browser's again. */
export function useBackend(backend: Backend | null | undefined, area: Area = 'local'): void {
  if (backend === undefined) standIns.delete(area);
  else standIns.set(area, backend);
}
type Page = {
  localStorage?: Backend;
  sessionStorage?: Backend;
  addEventListener?: (type: 'storage', fn: (e: { key: string | null; storageArea: unknown }) => void) => void;
};
const page = globalThis as Page;
function backend(area: Area): Backend | null {
  if (standIns.has(area)) return standIns.get(area)!;
  try { return (area === 'local' ? page.localStorage : page.sessionStorage) ?? null; } catch { return null; } // a sandbox can throw on the getter
}

/** The text kept under `name` as it is, for a rule that reads several keys by name (first-visit-rule.ts); null when
 *  nothing is kept or storage cannot be read. A module's own keys are read through their Key objects. */
export function readRaw(name: string, area: Area = 'local'): string | null {
  try { return backend(area)?.getItem(name) ?? null; } catch { return null; }
}

// ---- Who listens ----
const listeners: Record<Area, Map<string, Set<KeyListener>>> = { local: new Map(), session: new Map() };
function notify(area: Area, name: string | null, elsewhere: boolean) {
  const sets = name === null ? [...listeners[area].values()] : [listeners[area].get(name)];
  for (const set of sets) {
    for (const fn of [...(set || [])]) { try { fn(elsewhere); } catch (e) { console.error(e); } }
  }
}
/** Another tab changed the key `name` (null: it cleared all of `area`). The browser's 'storage' event comes here;
 *  the tests call it to stand in for one. */
export function changedElsewhere(name: string | null, area: Area = 'local'): void {
  notify(area, name, true);
}
let listening = false;
function listenToOtherTabs() {
  if (listening) return;
  listening = true;
  page.addEventListener?.('storage', (e) => {
    let area: Area | null = null;
    try { area = e.storageArea === page.localStorage ? 'local' : e.storageArea === page.sessionStorage ? 'session' : null; } catch { /* blocked */ }
    if (area) changedElsewhere(e.key, area);
  });
}

// ---- Keys ----
const resettable: Key<unknown>[] = [];
/** Defines a key: once, in the module it belongs to. */
export function defineKey<T>(name: string, spec: KeySpec<T>): Key<T> {
  const area = spec.area || 'local';
  function write(raw: string | null) {
    const b = backend(area);
    if (!b) return false;
    try {
      if (raw === null) b.removeItem(name);
      else b.setItem(name, raw);
    } catch { return false; } // full or blocked: it stays as it was
    notify(area, name, false);
    return true;
  }
  const key: Key<T> = {
    name,
    area,
    get() {
      try {
        const raw = backend(area)?.getItem(name);
        if (raw != null) {
          const v = spec.parse(raw);
          if (v !== undefined) return v;
        }
      } catch { /* not readable: the default */ }
      return spec.default();
    },
    set(value) {
      let raw: string | null;
      try { raw = spec.serialize(value); } catch { return false; }
      return write(raw);
    },
    remove: () => write(null),
    onChange(fn) {
      listenToOtherTabs();
      const map = listeners[area];
      if (!map.has(name)) map.set(name, new Set());
      map.get(name)!.add(fn);
      return () => { map.get(name)?.delete(fn); };
    },
  };
  if (spec.resets) resettable.push(key);
  return key;
}

/** A switch, kept as '1' while it is on; off removes the key. */
export function flagKey(name: string, opts: { area?: Area } = {}): Key<boolean> {
  return defineKey(name, { ...opts, parse: (raw) => raw === '1', serialize: (on) => (on ? '1' : null), default: () => false });
}
/** Text kept as it is; null: none (the key is removed). */
export function textKey(name: string, opts: { area?: Area; resets?: boolean } = {}): Key<string | null> {
  return defineKey<string | null>(name, { ...opts, parse: (raw) => raw, serialize: (v) => v, default: () => null });
}
/** A value kept as JSON. clean() checks what was read (undefined: not valid, the default); empty(value): kept as
 *  nothing (the key is removed). */
export function jsonKey<T>(name: string, spec: {
  clean(saved: unknown): T | undefined;
  default(): T;
  empty?(value: T): boolean;
  area?: Area;
}): Key<T> {
  return defineKey(name, {
    area: spec.area,
    parse: (raw) => spec.clean(JSON.parse(raw)),
    serialize: (v) => (spec.empty?.(v) ? null : JSON.stringify(v)),
    default: spec.default,
  });
}
/**
 * A remembered list (the search history, the saved places), kept as { v: 1, items: [...] }; empty, it is not kept at
 * all. Every item read is checked by clean() (null: left out), so a list that was partly written by another version
 * still gives what is right in it; [] when nothing is kept or it cannot be read.
 */
export function storedList<T>(name: string, clean: (item: unknown) => T | null): Key<T[]> {
  return defineKey<T[]>(name, {
    parse(raw) {
      const saved = JSON.parse(raw);
      if (!saved || !Array.isArray(saved.items)) return undefined;
      return (saved.items as unknown[]).map(clean).filter((x): x is T => x !== null);
    },
    serialize: (items) => (items.length ? JSON.stringify({ v: 1, items }) : null),
    default: () => [],
  });
}

/** Settings › Reset all settings: removes every key defined with `resets` (the theme, the time sheet's mode). */
export function resetKeys(): void {
  for (const key of resettable) key.remove();
}
