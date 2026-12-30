export interface Backend {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}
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
type Page = {
  localStorage?: Backend;
  sessionStorage?: Backend;
  addEventListener?: (type: 'storage', fn: (e: { key: string | null; storageArea: unknown }) => void) => void;
};
const standIns = new Map<Area, Backend | null>(),
  page = globalThis as Page,
  resettable: Key<unknown>[] = [];
const listeners: Record<Area, Map<string, Set<KeyListener>>> = { local: new Map(), session: new Map() };
let listening = false;
export const useBackend = (backend: Backend | null | undefined, area: Area = 'local'): void => {
  backend === undefined ? standIns.delete(area) : standIns.set(area, backend);
};
function backend(area: Area): Backend | null {
  if (standIns.has(area)) return standIns.get(area)!;
  try {
    return (area === 'local' ? page.localStorage : page.sessionStorage) ?? null;
  } catch {
    return null;
  }
}
/** For read-modify-write operations, only null means that the key is absent. */
export function readRaw(name: string, area: Area = 'local'): string | null | undefined {
  try {
    return backend(area)?.getItem(name);
  } catch {
    return undefined;
  }
}
function notify(area: Area, name: string | null, elsewhere: boolean) {
  for (const set of name === null ? [...listeners[area].values()] : [listeners[area].get(name)])
    for (const fn of [...(set || [])])
      try {
        fn(elsewhere);
      } catch (e) {
        console.error(e);
      }
}
export const changedElsewhere = (name: string | null, area: Area = 'local'): void => notify(area, name, true);
function listenToOtherTabs() {
  if (listening) return;
  listening = true;
  page.addEventListener?.('storage', (e) => {
    try {
      const area: Area | null =
        e.storageArea === page.localStorage ? 'local' : e.storageArea === page.sessionStorage ? 'session' : null;
      if (area) changedElsewhere(e.key, area);
    } catch {}
  });
}
export function defineKey<T>(name: string, spec: KeySpec<T>): Key<T> {
  const area = spec.area || 'local';
  const write = (raw: string | null) => {
    const b = backend(area);
    if (!b) return false;
    try {
      raw === null ? b.removeItem(name) : b.setItem(name, raw);
    } catch {
      return false;
    }
    notify(area, name, false);
    return true;
  };
  const key: Key<T> = {
    name,
    area,
    get() {
      try {
        const raw = readRaw(name, area),
          v = raw != null ? spec.parse(raw) : undefined;
        if (v !== undefined) return v;
      } catch {}
      return spec.default();
    },
    set: (value) => {
      try {
        return write(spec.serialize(value));
      } catch {
        return false;
      }
    },
    remove: () => write(null),
    onChange(fn) {
      listenToOtherTabs();
      const set = (listeners[area].get(name) ?? listeners[area].set(name, new Set()).get(name)!).add(fn);
      return () => {
        set.delete(fn);
      };
    },
  };
  if (spec.resets) resettable.push(key);
  return key;
}
export const flagKey = (name: string, opts: { area?: Area } = {}): Key<boolean> =>
  defineKey(name, { ...opts, parse: (raw) => raw === '1', serialize: (on) => (on ? '1' : null), default: () => false });
export const textKey = (name: string, opts: { area?: Area; resets?: boolean } = {}): Key<string | null> =>
  defineKey<string | null>(name, { ...opts, parse: (raw) => raw, serialize: (v) => v, default: () => null });
export const jsonKey = <T>(
  name: string,
  spec: { clean(saved: unknown): T | undefined; default(): T; empty?(value: T): boolean; area?: Area },
): Key<T> =>
  defineKey(name, {
    area: spec.area,
    parse: (raw) => spec.clean(JSON.parse(raw)),
    serialize: (v) => (spec.empty?.(v) ? null : JSON.stringify(v)),
    default: spec.default,
  });
export const storedList = <T>(name: string, clean: (item: unknown) => T | null): Key<T[]> =>
  defineKey<T[]>(name, {
    parse: (raw) =>
      ((s) => (Array.isArray(s?.items) ? s.items.map(clean).filter((x): x is T => x !== null) : undefined))(
        JSON.parse(raw) as { items?: unknown } | null,
      ),
    serialize: (items) => (items.length ? JSON.stringify({ v: 1, items }) : null),
    default: () => [],
  });
export const removeById = <T extends { id: string }>(key: Key<T[]>, items: T[], id: string): boolean =>
  ((left) => left.length === items.length || key.set(left))(items.filter((e) => e.id !== id));
export const resetKeys = (): void => {
  for (const key of resettable) key.remove();
};
