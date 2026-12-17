// Typed localStorage/sessionStorage wrapper with safe fallbacks, reset registry, and cross-tab events.
export interface Backend { getItem(key: string): string | null; setItem(key: string, value: string): void; removeItem(key: string): void }
export type Area = 'local' | 'session';
export type KeyListener = (elsewhere: boolean) => void;

export interface Key<T> {
  readonly name: string;
  readonly area: Area;
  get(): T;
  set(value: T): boolean;
  remove(): boolean;
  onChange(fn: KeyListener): () => void;
}
export interface KeySpec<T> {
  area?: Area;
  parse(raw: string): T | undefined;
  serialize(value: T): string | null;
  default(): T;
  resets?: boolean;
}

const standIns = new Map<Area, Backend | null>();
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
  try { return (area === 'local' ? page.localStorage : page.sessionStorage) ?? null; } catch { return null; }
}

const listeners: Record<Area, Map<string, Set<KeyListener>>> = { local: new Map(), session: new Map() };
function notify(area: Area, name: string | null, elsewhere: boolean) {
  const sets = name === null ? [...listeners[area].values()] : [listeners[area].get(name)];
  for (const set of sets) for (const fn of [...(set || [])]) { try { fn(elsewhere); } catch (e) { console.error(e); } }
}

export function changedElsewhere(name: string | null, area: Area = 'local'): void { notify(area, name, true); }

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

const resettable: Key<unknown>[] = [];

export function defineKey<T>(name: string, spec: KeySpec<T>): Key<T> {
  const area = spec.area || 'local';
  function write(raw: string | null) {
    const b = backend(area);
    if (!b) return false;
    try {
      if (raw === null) b.removeItem(name);
      else b.setItem(name, raw);
    } catch { return false; }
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
      } catch { /* fallback to default */ }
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

export const flagKey = (name: string, opts: { area?: Area } = {}): Key<boolean> =>
  defineKey(name, { ...opts, parse: (raw) => raw === '1', serialize: (on) => (on ? '1' : null), default: () => false });

export const textKey = (name: string, opts: { area?: Area; resets?: boolean } = {}): Key<string | null> =>
  defineKey<string | null>(name, { ...opts, parse: (raw) => raw, serialize: (v) => v, default: () => null });

export function jsonKey<T>(name: string, spec: { clean(saved: unknown): T | undefined; default(): T; empty?(value: T): boolean; area?: Area }): Key<T> {
  return defineKey(name, {
    area: spec.area,
    parse: (raw) => spec.clean(JSON.parse(raw)),
    serialize: (v) => (spec.empty?.(v) ? null : JSON.stringify(v)),
    default: spec.default,
  });
}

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

export function resetKeys(): void {
  for (const key of resettable) key.remove();
}
