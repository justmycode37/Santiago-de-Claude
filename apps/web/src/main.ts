import { fetchAhead, load, LoadError } from './lazy.ts';
import { LAYERS, type LayerEntry } from './layers.ts';
import { LAYERS_OF_13, LAYERS_OF_OLD } from './shell/look.ts';
import { setAppLoader, visit } from './app/app-bridge.ts';
import { askedFor } from './extensions/start-time.ts';
import { bootNow, type BootHandle } from './shell/boot-now.ts';
import { h, kBtn } from './dom.ts';

type CapGlobal = { Capacitor?: { isNativePlatform?(): boolean } };
const root = document.documentElement;
const cap = () => (window as unknown as CapGlobal).Capacitor;
const onHide = (fn: () => void) =>
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') fn();
  });

// Hold geolocation synchronously before DOMContentLoaded if the onboarding tour is going to run.
if (root.dataset.onboarding && window.EARLY_GEO) window.EARLY_GEO.held = true;

// Inline tiny startup predicates so main.js stays minimal.
const stylesCame = () =>
  [...document.querySelectorAll<HTMLLinkElement>('link[rel="stylesheet"][href*="look-"]')].every((l) => {
    try {
      return !!l.sheet?.cssRules.length;
    } catch {
      return false;
    }
  });
const look13 = (() => {
  if (root.dataset.look !== '13') return false;
  if (!stylesCame()) {
    delete root.dataset.look;
    root.dataset.lookLost = '';
    return false;
  }
  return true;
})();

const LAYERS_13 = new Set([
  'page',
  'trip-away',
  'journey-map',
  'trip-map',
  'trip-menu',
  'now-menu',
  'look-menu',
  'look-layers',
  'look-card',
]);
const REOPENS = new Set(['home', 'plan', 'trip', 'follow', 'settings', 'language', 'addons']);
const PASSED = new Set(['step', 'journey-sheet', 'page', 'trip-away', 'journey-map', 'trip-map']);
const isMark = (m: unknown): m is { layers: LayerEntry[] } =>
  !!m && typeof m === 'object' && Array.isArray((m as { layers?: unknown }).layers);
const needsFrame = (state: unknown): boolean =>
  ((m) => isMark(m) && m.layers.some((l) => LAYERS_13.has(l.k)))((state as { layers?: unknown } | null)?.layers);
const resumable = (layers: readonly LayerEntry[]): LayerEntry[] => {
  const plan = layers.findIndex((l) => l.k === 'plan'),
    clean = layers.filter((l, i) => !PASSED.has(l.k) && (i > plan || REOPENS.has(l.k)));
  const stop = clean.findIndex((l) => !REOPENS.has(l.k));
  return stop < 0 ? clean : clean.slice(0, stop);
};
const RESUME_KEY = {
  get(): { layers: LayerEntry[]; at: number } | null {
    try {
      const o = JSON.parse(localStorage.getItem('resume') || 'null') as { layers?: unknown; at?: unknown } | null;
      if (!o || typeof o.at !== 'number' || !Array.isArray(o.layers)) return null;
      const layers = o.layers.filter(
        (l): l is LayerEntry => !!l && typeof l === 'object' && typeof l.k === 'string' && typeof l.id === 'string',
      );
      return layers.length ? { layers, at: o.at } : null;
    } catch {
      return null;
    }
  },
  set(v: { layers: LayerEntry[]; at: number } | null) {
    try {
      v ? localStorage.setItem('resume', JSON.stringify(v)) : localStorage.removeItem('resume');
    } catch {}
  },
};

function startResume(layersApi: { onChange(fn: () => void): void }) {
  if (!cap()?.isNativePlatform?.()) return;
  const keep = () => {
    const out = resumable(
      (Array.isArray(history.state?.layers?.layers) ? history.state.layers.layers : []) as LayerEntry[],
    );
    RESUME_KEY.set(out.length ? { layers: out, at: Date.now() } : null);
  };
  layersApi.onChange(keep);
  addEventListener('pagehide', keep);
  onHide(keep);
}
function resumedLayers(): LayerEntry[] | null {
  const q = new URLSearchParams(window.location.search),
    nofollow = q.has('nofollow'),
    kept = q.has('resume') ? RESUME_KEY.get() : null;
  if (!q.has('resume')) return null;
  ['resume', 'nofollow'].forEach((k) => q.delete(k));
  history.replaceState(
    history.state,
    '',
    window.location.pathname + (q.toString() ? `?${q}` : '') + window.location.hash,
  );
  return !kept || Date.now() - kept.at >= 12 * 3600_000
    ? null
    : nofollow
      ? kept.layers.filter((l) => l.k !== 'follow')
      : kept.layers;
}
function cacheMap() {
  const sw = navigator.serviceWorker,
    answered = !!sw?.controller;
  if (!sw || !window.isSecureContext) return;
  const keep = (worker: ServiceWorker | null) => {
    const url =
      (performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming | undefined)?.name ??
      window.location.href;
    const build = document.querySelector('script[type="module"][src]')?.getAttribute('src')?.replace(/^.*\//, '') ?? '';
    worker?.postMessage({ keepPage: { url, build } });
  };
  sw.addEventListener(
    'message',
    (e) => (e.data as { whichPage?: boolean } | null)?.whichPage && keep(e.source as ServiceWorker | null),
  );
  const register = () => {
    if (answered) void keepAppRest();
    void sw.register('sw.js', { updateViaCache: 'none' }).then(
      (reg) => {
        if (!answered) return;
        reg.addEventListener('updatefound', () => keep(reg.installing));
        keep(reg.installing ?? reg.waiting);
      },
      () => {},
    );
    if (!answered) void sw.ready.then((reg) => keep(reg.active)).catch(() => {});
  };
  document.readyState === 'complete' ? register() : addEventListener('load', register, { once: true });
}

const BOOT_WORDS: Record<string, readonly [string, string]> = {
  en: ['Now', 'Where to?'],
  de: ['Jetzt', 'Wohin?'],
  fr: ['Maintenant', 'Où aller\u00a0?'],
  it: ['Adesso', 'Verso dove?'],
};
let savedLang: string | null = null;
try {
  savedLang = localStorage.getItem('app-language');
} catch {}
const knownLang = !savedLang || savedLang in BOOT_WORDS;
visit.asked = askedFor(location.hash, location.search, history.state);
const fastNow = look13 && knownLang && !visit.asked && !root.dataset.onboarding && !needsFrame(history.state);

let boot: BootHandle | null = null;
let appP: Promise<void> | null = null;
let mapP: Promise<unknown> | null = null;
let frameStarted = false;
let layersStarted = false;
let swNewer = false;
navigator.serviceWorker?.addEventListener('message', (e) => {
  if ((e.data as { newerVersion?: boolean } | null)?.newerVersion) swNewer = true;
});

// The worker of a version before this one does not keep app-rest.css, and right after an update it still answers: the page keeps the file
// itself (in the worker's store, where the next one finds it), and takes it from there when it starts again without a connection.
async function keepAppRest() {
  const link = document.getElementById('appRestCss') as HTMLLinkElement | null;
  if (!link?.href || location.origin === 'https://localhost') return;
  try {
    const kept = await caches.open('santiago-map-code-v1'),
      file = link.href.replace(/\?.*$/, '');
    if (!(await kept.match(file))) await kept.add(file);
  } catch {}
}
async function keptAppRest(href: string): Promise<HTMLStyleElement | null> {
  try {
    // (without https there is no store)
    const css = await (await caches.match(new URL(href, document.baseURI).href, { ignoreSearch: true }))?.text();
    return css ? Object.assign(document.createElement('style'), { id: 'appRestCss', textContent: css }) : null;
  } catch {
    return null;
  }
}

function ensureAppRest(): Promise<void> {
  const link = document.getElementById('appRestCss') as HTMLLinkElement | null;
  if (!link) return Promise.resolve();
  const hasRules = (el: HTMLLinkElement) => {
    try {
      return !!el.sheet?.cssRules.length;
    } catch {
      return false;
    }
  };
  if (link.media === 'all' && hasRules(link)) return Promise.resolve();
  if (hasRules(link)) {
    link.media = 'all';
    return Promise.resolve();
  }
  const href = link.getAttribute('href') || '';
  const insertFresh = () =>
    new Promise<boolean>((resolve) => {
      const fresh = document.createElement('link');
      fresh.id = 'appRestCss';
      fresh.rel = 'stylesheet';
      fresh.href = href;
      fresh.onload = () => resolve(true);
      fresh.onerror = () =>
        void keptAppRest(href).then((style) => {
          style ? fresh.replaceWith(style) : fresh.remove();
          resolve(!!style);
        });
      const before = document.querySelector('link[href*="look-pages-"]') || document.getElementById('lookPages');
      if (link.isConnected) link.replaceWith(fresh);
      else if (before?.parentNode) before.parentNode.insertBefore(fresh, before);
      else document.head.append(fresh);
    });
  // (the app does not start without its styles: the search and Settings would be blank)
  return new Promise<void>((resolve, reject) => {
    let settled = false,
      failedOnce = false;
    const done = () => {
      if (!settled) {
        settled = true;
        resolve();
      }
    };
    const onFail = () => {
      if (failedOnce) return;
      failedOnce = true;
      void insertFresh().then((ok) => (ok ? done() : reject(new LoadError('Could not load ' + href, 'offline'))));
    };
    link.addEventListener(
      'load',
      () => {
        link.media = 'all';
        done();
      },
      { once: true },
    );
    link.addEventListener('error', onFail, { once: true });
    if (link.sheet) {
      if (hasRules(link)) {
        link.media = 'all';
        done();
      } else onFail();
    }
  });
}

function handleBootFailure(e: unknown) {
  console.error('App failed to start', e);
  boot?.consume();
  boot = null;
  root.removeAttribute('data-shell');
  root.removeAttribute('data-started');
  root.removeAttribute('data-starting');
  if (e instanceof LoadError && e.failure === 'updated' && typeof window.scriptFailed === 'function') {
    window.scriptFailed(e.files?.[0] || import.meta.url);
    return;
  }
  window.startGaveUp?.();
}

function loadMapOnly(): Promise<unknown> {
  return (mapP ??= load(import.meta.url, () => import('./app/map.ts')).catch(() => {
    mapP = null;
  }));
}

function startFrameFast(bootHandle: BootHandle | null): Promise<void> {
  let pending: BootHandle | null = bootHandle,
    box: HTMLElement | null = null,
    behind: HTMLElement[] = [],
    busy = false;
  const run = () =>
    load(import.meta.url, () => import('./shell/frame.ts')).then(async (m) => {
      if (m.needsImmediateTrip()) await m.preloadTrip();
      const b = pending;
      pending = null;
      m.start(b);
    });
  const gone = () => {
    removeEventListener('online', again);
    behind.forEach((el) => {
      el.inert = false;
    });
    box?.remove();
    [box, behind] = [null, []];
  };
  const tell = (e: unknown) => {
    console.warn('The new look did not start', e);
    const why = e instanceof LoadError ? e.failure : 'stuck',
      reload = why !== 'offline',
      first = !box;
    document.querySelector('.look-still')?.remove();
    pending?.consume();
    pending = null;
    box ??= h('div', 'start-failure');
    box.setAttribute('role', 'alert');
    const text =
      why === 'updated'
        ? 'A newer version of the app is there. Reload the page to use it.'
        : 'The page could not be loaded. Check the connection and try again.';
    const button = kBtn('', null, reload ? () => location.reload() : again, reload ? 'Reload' : 'Try again');
    box.replaceChildren(h('div', null, h('p', null, text), button));
    if (!first) return void button.focus();
    behind = [...document.body.children].filter((el): el is HTMLElement => el instanceof HTMLElement && !el.inert);
    behind.forEach((el) => {
      el.inert = true;
    });
    document.body.append(box);
    addEventListener('online', again);
    button.focus();
  };
  const go = () => run().then(gone, tell);
  function again() {
    if (busy) return;
    busy = true;
    void go().finally(() => {
      busy = false;
    });
  }
  return go();
}

function loadApp(): Promise<void> {
  return (appP ??= Promise.all([load(import.meta.url, () => import('./app-boot.ts')), ensureAppRest()])
    .then(([{ bootApp, home, setBootHandle, startFrame }]) => {
      bootApp(look13, swNewer);
      root.setAttribute('data-started', '');
      if (!frameStarted) {
        frameStarted = true;
        setBootHandle(boot);
        boot = null;
        const frame = look13 ? startFrame() : null;
        const openLayers = () => {
          if (layersStarted) return;
          layersStarted = true;
          LAYERS.start(resumedLayers(), look13 ? undefined : home.start(), look13 ? LAYERS_OF_OLD : LAYERS_OF_13);
          startResume(LAYERS);
        };
        frame && needsFrame(history.state) ? void frame.then(openLayers) : openLayers();
      } else if (!layersStarted) {
        layersStarted = true;
        LAYERS.start(resumedLayers(), undefined, LAYERS_OF_OLD);
        startResume(LAYERS);
      }
      if (!look13) {
        const q = document.getElementById('q') as HTMLInputElement | null;
        if (q && (q.value || document.activeElement === q))
          q.dispatchEvent(new Event(q.value ? 'input' : 'focus', { bubbles: true }));
      }
    })
    .catch((e) => {
      appP = null;
      handleBootFailure(e);
    }));
}

setAppLoader(loadApp);
cacheMap();

if (fastNow) {
  const winW = innerWidth,
    isDesktop = winW >= 1000;
  boot = bootNow(
    () => {
      void loadApp();
    },
    BOOT_WORDS[savedLang || 'en'],
    winW,
  );
  frameStarted = true;
  const takenBoot = boot;
  boot = null;
  // On desktop, start MapLibre canvas creation in parallel with the lightweight real shell (without waiting for app-boot).
  if (isDesktop) void loadMapOnly();
  const frameP = startFrameFast(takenBoot);
  void frameP.then(() => {
    if (!layersStarted) {
      layersStarted = true;
      LAYERS.start(resumedLayers(), undefined, LAYERS_OF_OLD);
      startResume(LAYERS);
    }
    // Load the map canvas first on phones so MapLibre doesn't share 4G bandwidth with app-boot; on desktop overlap both.
    const startRest = () => {
      if (!appP) void loadApp();
    };
    if (isDesktop || document.hidden) {
      if (!isDesktop) void loadMapOnly();
      startRest();
    } else {
      const map = loadMapOnly();
      // (its files come behind the map's: the app then starts without another wait for the server)
      fetchAhead(import.meta.url, () => import('./app-boot.ts'));
      void map.then(startRest, startRest);
    }
  });
} else {
  if (look13 && innerWidth >= 1000) void loadMapOnly();
  // (a link opens the search or a trip: their files are asked for with the app's, not after it)
  if (look13)
    void load(import.meta.url, () => import('./shell/frame.ts'))
      .then((m) => (m.needsImmediateTrip() ? m.preloadTrip() : undefined))
      .catch(() => {});
  void loadApp();
}

// The last step: without it src/inline/start-guard.ts says that the page could not start. In the Android app the whole app has to have
// come first: by data-started it keeps an update for good (WebActivity.java), and goes back to the version before without it.
if (location.origin === 'https://localhost') root.setAttribute('data-starting', '');
else root.setAttribute('data-started', '');
