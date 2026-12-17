import type { StationJourneyWalk } from './station-journey-route.ts';
import { isRailLayout } from './station-layout.ts';
import { showToast } from './toast.ts';
import { load, reloadNote } from './lazy.ts';
import type { INDOORLOC } from './indoorloc.ts';
import type { SIGNLOC } from './signloc.ts';
import type { INDOORNAV } from './indoornav.ts';
import type { StationView } from './station-view.ts';
import type { StationRoute, StationRouteEndpoint, StationRoutePrefs, StationRouteResult, StationRouteStep, StationRouteWhy } from './station-route.ts';
import type { Station3DTrain } from './train-formation.ts';

export type Station3DEndpoint = StationRouteEndpoint & { label?: string };
export interface Station3DOpenOptions {
  journeyWalk?: () => Promise<StationJourneyWalk>; key: string; from?: Station3DEndpoint | null; to?: Station3DEndpoint | null;
  prefs?: StationRoutePrefs | null; title?: string; board?: Station3DTrain | null; alight?: Station3DTrain | null;
  returnFocus?: HTMLElement | null; explore?: boolean; firstPerson?: boolean;
}
export interface Station3DUser {
  ll?: LngLat; xy?: XY; level?: number | null; accuracy?: number; heading?: number | null;
  levelProbs?: Record<string, number>; levelProb?: number; levelSure?: boolean; at?: number;
}
export type Station3DErrorCode = 'nowebgl' | 'model' | 'three' | 'none' | 'updated';
export interface Station3DEventMap {
  open: { key: string; route: StationRouteResult | null; focus: { which: 'from' | 'to'; why: StationRouteWhy | 'no-router' | null } | null };
  close: undefined; opening: { key: string; replaces: string | null };
  done: { route: StationRouteResult | null }; step: { index: number; step: StationRouteStep | null };
  error: { code: Station3DErrorCode; message: string };
}

type Heard = [name: keyof Station3DEventMap, fn: (detail: never) => void];
type AnyFn = (detail: unknown) => void;

// Shared script & solid-index loaders (merged from station-solid-data.ts)
const scripts = new Map<string, Promise<void>>();
export function loadScript(src: string, low?: boolean): Promise<void> {
  if (!scripts.has(src)) scripts.set(src, new Promise<void>((resolve, reject) => {
    const s = document.createElement('script');
    s.src = src;
    s.async = true;
    if (low) s.fetchPriority = 'low';
    s.onload = () => resolve();
    s.onerror = () => {
      scripts.delete(src);
      s.remove();
      reject(new Error('Could not load ' + src));
    };
    document.head.appendChild(s);
  }));
  return scripts.get(src)!;
}
let indexP: Promise<void> | null = null;
export const readySolid = (): Promise<void> =>
  indexP ||= (window.STATION3D_SOLID_INDEX ? Promise.resolve() : loadScript('stations3d/solid-index.js')).catch((e) => {
    indexP = null;
    throw e;
  });
export const hasSolid = (key: string) => !!window.STATION3D_SOLID_INDEX?.[key];
export async function loadSolid(key: string): Promise<StationSolid> {
  if (!window.STATION3D_SOLID?.[key]) {
    await readySolid();
    const entry = window.STATION3D_SOLID_INDEX?.[key];
    if (!entry) throw new Error('No solid model for ' + key);
    await loadScript(entry.file);
  }
  const model = window.STATION3D_SOLID?.[key];
  if (!model) throw new Error('Missing solid model for ' + key);
  return model;
}

export const indoor: { loc: typeof INDOORLOC | null; sign: typeof SIGNLOC | null; nav: typeof INDOORNAV | null } = { loc: null, sign: null, nav: null };
let view: typeof StationView | null = null, router: typeof StationRoute | null = null;
export const stationRouter = () => router;

let indoorP: Promise<void> | null = null, svLoading: Promise<typeof StationView> | null = null, rendererP: Promise<unknown> | null = null;
let user: Station3DUser | null | undefined, userAt = 0, wanted: Station3DOpenOptions | null = null, lastOpen: Station3DEventMap['open'] | null = null;
const listeners: Heard[] = [], scans: ScanTextDetail[] = [];
const onScan = (e: CustomEvent<ScanTextDetail>) => { if (!indoor.nav && e.detail?.text) scans.push({ text: e.detail.text, at: e.detail.at || Date.now() }); };
window.addEventListener('scan:text', onScan as EventListener);
const loadRouter = () => load(import.meta.url, () => import('./station-route.ts')).then((m) => { router = m.StationRoute; });
const recent = (u: Station3DUser | null) => !u || u.at == null || Date.now() - u.at < 60e3;
const svOpen = () => !!view?.isOpen();

function loadIndoor() {
  return indoorP ||= Promise.all([
    indoor.loc ? null : load(import.meta.url, () => import('./indoorloc.ts')).then((m) => { indoor.loc = m.INDOORLOC; }),
    indoor.sign ? null : load(import.meta.url, () => import('./signloc.ts')).then((m) => { indoor.sign = m.SIGNLOC; }),
  ])
    .then(() => (indoor.nav ? null : load(import.meta.url, () => import('./indoornav.ts')).then((m) => { indoor.nav = m.INDOORNAV; })))
    .then(() => {
      if (user !== undefined && recent(user) && indoor.nav) indoor.nav.setUser(user, userAt);
      window.removeEventListener('scan:text', onScan as EventListener);
      for (const s of scans.splice(0)) window.dispatchEvent(new CustomEvent('scan:text', { detail: s }));
      if (indoor.nav && lastOpen && svOpen()) indoor.nav.attach(lastOpen);
    })
    .catch((e) => {
      indoorP = null;
      console.warn(e.message);
    });
}
function loadView(): Promise<typeof StationView> {
  return svLoading ||= load(import.meta.url, () => import('./station-view.ts')).then((m) => {
    const sv = view = m.StationView;
    for (const [name, fn] of listeners) sv.on(name, fn as AnyFn);
    sv.on('open', (info) => {
      lastOpen = isRailLayout(info.key) ? null : info;
      if (lastOpen && !indoor.nav) loadIndoor();
    });
    sv.on('close', () => { lastOpen = null; });
    sv.on('opening', () => { lastOpen = null; });
    if (user !== undefined && recent(user)) sv.setUser(user);
    return sv;
  }).catch((e) => {
    svLoading = null;
    throw e;
  });
}
function loadRenderer() {
  if (rendererP) return;
  if (navigator.onLine) {
    try {
      const im = JSON.parse(document.querySelector('script[type="importmap"]')?.textContent || '{}').imports as Record<string, string> | undefined;
      if (im?.three) {
        const files = [im.three, ...(im['three/addons/'] ? [im['three/addons/'] + 'controls/OrbitControls.js', im['three/addons/'] + 'utils/BufferGeometryUtils.js'] : [])];
        for (const href of files) fetch(href, { mode: 'cors', credentials: 'same-origin' }).catch(() => {});
      }
    } catch { /* ignore */ }
  }
  rendererP = load(import.meta.url, () => import('./station3d-solid.ts')).catch(() => { rendererP = null; });
}
function failed(opts: Station3DOpenOptions, err: Station3DEventMap['error'] = { code: 'three', message: 'Check your connection, then try again.' }) {
  if (wanted !== opts) return;
  wanted = null;
  showToast(err.code === 'none' ? 'There is no 3D view of this station.' : err.code === 'updated' ? err.message : 'The 3D view could not be loaded.');
  for (const [name, fn] of listeners.slice()) {
    if (name === 'error') {
      try { fn(err as never); } catch (e) { console.error(e); }
    }
  }
}

export const Station3D = {
  has: (uic: string | number): string | null => window.STATION3D_INDEX?.[String(uic)] || null,
  open(opts: Station3DOpenOptions): void {
    wanted = opts;
    loadRenderer();
    loadView().then((sv) => sv.ready().then(() => sv)).then((sv) => {
      if (wanted !== opts) return;
      if (!svOpen() && opts.returnFocus?.closest('[inert]')) {
        wanted = null;
        return;
      }
      if (!sv.has(opts.key)) {
        failed(opts, { code: 'none', message: 'There is no 3D view of this station.' });
        return;
      }
      wanted = null;
      sv.open(opts);
      if (!isRailLayout(opts.key)) loadIndoor();
    }, (e) => {
      const reload = reloadNote(e, 'to open the 3D view');
      failed(opts, reload ? { code: 'updated', message: reload } : undefined);
    });
  },
  setUser(u: Station3DUser | null | undefined): void {
    user = u || null;
    userAt = performance.now();
    if (view) view.setUser(u);
  },
  close(): void {
    wanted = null;
    if (svOpen()) view!.close();
  },
  isOpen: (): boolean => wanted !== null || svOpen(),
  on: <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void): () => void => {
    listeners.push([name, fn as (detail: never) => void]);
    if (view && svLoading) view.on(name, fn);
    return () => Station3D.off(name, fn);
  },
  off: <K extends keyof Station3DEventMap>(name: K, fn: (detail: Station3DEventMap[K]) => void): void => {
    const i = listeners.findIndex(([n, f]) => n === name && f === fn);
    if (i >= 0) listeners.splice(i, 1);
    if (view) view.off(name, fn);
  },
  preload: (key?: string | null, withIndoor = true): Promise<boolean> => {
    if (withIndoor) loadIndoor();
    loadRenderer();
    return loadView().then((sv) => sv.ready().then(() => (key && sv.has(key) ? sv.preload(key) : false))).catch(() => false);
  },
  loadData: (key: string, low?: boolean): Promise<StationModel | null> => {
    if (!/^[a-z0-9-]+$/.test(String(key))) return Promise.resolve(null);
    const have = () => window.STATION3D?.[key];
    return Promise.all([have() ? null : loadScript('stations3d/' + key + '.js', low), router ? null : loadRouter()])
      .then(() => (have() && router ? have()! : null), () => null);
  },
};
