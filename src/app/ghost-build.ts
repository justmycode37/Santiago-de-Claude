// ---- Where the glass stations are built and kept (docs/map-terrain.md) ----
// Built in a worker (ghost-worker.ts), so the map never waits for them; kept on this device (IndexedDB), so a station
// seen before is there at once, without even loading its data again. What is kept is named by the station, the
// version of the geometry and the build of the app (a new deploy brings new code and new data: built again), and
// dropped once there are more than KEEP.
import { stationExtras, stationGhost, type GhostMesh, type MapBuilding, type StationGhostOptions } from '../ghost-geometry.ts';
import type { StationAnswer as GhostAnswer, StationAsk as GhostAsk } from './ghost-worker.ts';

declare const __GHOST_WORKER__: string | undefined;

/** Raise when what stationGhost() makes changes: what is kept is built again. */
const GEOMETRY_VERSION = 2;
/** Stations kept on the device at most (each some 50–900 kB). */
const KEEP = 60;

/** A station's glass as it is kept: the mesh, and what the base map's buildings over it are fitted to. */
export interface BuiltGhost { mesh: GhostMesh; floors: XY[][]; outside: XY[][] }

// ---- the worker (or, where there is none, the same work on the page) ----
let worker: Worker | null | undefined;
let nextId = 1;
const waiting = new Map<number, { resolve: (a: GhostAnswer) => void }>();
type Ask = GhostAsk extends infer A ? (A extends unknown ? Omit<A, 'id'> : never) : never;
function ask(msg: Ask, transfer: Transferable[] = []): Promise<GhostAnswer> {
  if (worker === undefined) {
    try { worker = typeof __GHOST_WORKER__ === 'string' && window.Worker ? new Worker(new URL(__GHOST_WORKER__, document.baseURI)) : null; } catch { worker = null; }
    if (worker) worker.onmessage = (e: MessageEvent<GhostAnswer>) => { waiting.get(e.data.id)?.resolve(e.data); waiting.delete(e.data.id); };
  }
  const id = nextId++;
  if (!worker) {
    // (no worker: built here, after the frame)
    return new Promise((resolve) => setTimeout(() => {
      try {
        if (msg.type === 'station') { const g = stationGhost(msg.solid, msg.opts); resolve({ id, ...g }); }
        else resolve({ id, mesh: stationExtras(msg.buildings, msg.floors, msg.outside) });
      } catch (e) { resolve({ id, error: String(e) }); }
    }, 0));
  }
  return new Promise((resolve) => { waiting.set(id, { resolve }); worker!.postMessage({ ...msg, id }, transfer); });
}

/** A station's glass, built off the page's thread. */
export async function buildStation(solid: StationSolid, opts: StationGhostOptions): Promise<BuiltGhost> {
  const a = await ask({ type: 'station', solid, opts });
  if ('error' in a) throw new Error(a.error);
  return { mesh: a.mesh, floors: a.floors ?? [], outside: a.outside ?? [] };
}
/** The base map's buildings over a station, as glass, built off the page's thread. */
export async function buildExtras(buildings: MapBuilding[], floors: XY[][], outside: XY[][]): Promise<GhostMesh> {
  const a = await ask({ type: 'extras', buildings, floors, outside });
  if ('error' in a) throw new Error(a.error);
  return a.mesh;
}

// ---- kept on the device ----
// the build of the app: the name of its main script, which changes with every deploy
const BUILD = (document.querySelector<HTMLScriptElement>('script[type="module"][src*="main-"]')?.src.split('/').pop() ?? 'dev');
let dbP: Promise<IDBDatabase | null> | null = null;
function db(): Promise<IDBDatabase | null> {
  dbP ||= new Promise((resolve) => {
    try {
      const req = indexedDB.open('santiago-glass', 1);
      // the meshes, and when each was kept (apart: the oldest are found without reading the meshes)
      req.onupgradeneeded = () => { req.result.createObjectStore('ghosts'); req.result.createObjectStore('kept'); };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => resolve(null);
    } catch { resolve(null); }
  });
  return dbP;
}
const name = (key: string, part: string) => `${GEOMETRY_VERSION}|${BUILD}|${part}|${key}`;

/** What is kept of a station ('station' or 'extras'), or null. */
export async function kept<T>(key: string, part: 'station' | 'extras'): Promise<T | null> {
  const d = await db();
  if (!d) return null;
  return new Promise((resolve) => {
    try {
      const req = d.transaction('ghosts').objectStore('ghosts').get(name(key, part));
      req.onsuccess = () => resolve((req.result as T) ?? null);
      req.onerror = () => resolve(null);
    } catch { resolve(null); }
  });
}
/** Keeps a station's part; the oldest kept go once there are more than KEEP, and those of other builds at once. */
export async function keep(key: string, part: 'station' | 'extras', value: unknown): Promise<void> {
  const d = await db();
  if (!d) return;
  try {
    const tx = d.transaction(['ghosts', 'kept'], 'readwrite');
    const ghosts = tx.objectStore('ghosts'), when = tx.objectStore('kept');
    ghosts.put(value, name(key, part));
    when.put(Date.now(), name(key, part));
    // what is kept, and when, read in one go (the times only: not the meshes)
    const entries: { k: string; at: number }[] = [];
    const cursor = when.openCursor();
    cursor.onsuccess = () => {
      const c = cursor.result;
      if (c) { entries.push({ k: String(c.key), at: c.value as number }); c.continue(); return; }
      const stale = entries.filter((e) => !e.k.startsWith(`${GEOMETRY_VERSION}|${BUILD}|`));
      const fresh = entries.filter((e) => !stale.includes(e)).sort((x, y) => x.at - y.at);
      for (const e of [...stale, ...fresh.slice(0, Math.max(0, fresh.length - KEEP * 2))]) { ghosts.delete(e.k); when.delete(e.k); }
    };
  } catch { /* not kept: built again next time */ }
}
