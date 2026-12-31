import { fetchAhead, load, LoadError } from './lazy.ts';
import { loadRules } from './rules.ts';
import { LAYERS } from './layers.ts';
import { needsFrame } from './resume.ts';
import { LAYERS_OF_13, LAYERS_OF_OLD } from './shell/look.ts';
import { setAppLoader, visit } from './app/app-bridge.ts';
import { askedFor } from './extensions/start-time.ts';
import { bootNow, type BootHandle } from './shell/boot-now.ts';
import { h, kBtn } from './dom.ts';
import { placeSettled } from './place-kept.ts';

const root = document.documentElement;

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
  if (!link?.href) return;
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
  if (e instanceof LoadError && e.failure === 'updated' && typeof window.scriptFailed === 'function') {
    window.scriptFailed(e.files?.[0] || import.meta.url);
    return;
  }
  window.startGaveUp?.();
}

function loadMapOnly(): Promise<unknown> {
  if (mapP) return mapP;
  fetchAhead(import.meta.url, () => import('./app/map.ts'));
  // (it opens at the last place as soon as it is read)
  return (mapP = placeSettled()
    .then(() => load(import.meta.url, () => import('./app/map.ts')))
    .catch(() => {
      mapP = null;
    }));
}

// Download the UI in parallel with Rust. Evaluate it only after the client can
// resolve preferences, keeping startup synchronous and a failed load retryable.
async function loadClient() {
  try {
    await Promise.all([loadRules(), placeSettled()]);
  } catch (e) {
    const retry = e instanceof TypeError || (e instanceof Error && e.name === 'TimeoutError');
    throw new LoadError('Could not load the local client', retry ? 'offline' : 'stuck');
  }
}

async function loadFrame() {
  fetchAhead(import.meta.url, () => import('./shell/frame.ts'));
  await loadClient();
  return load(import.meta.url, () => import('./shell/frame.ts'));
}

async function loadBoot() {
  fetchAhead(import.meta.url, () => import('./app-boot.ts'));
  await loadClient();
  return load(import.meta.url, () => import('./app-boot.ts'));
}

function startFrameFast(bootHandle: BootHandle | null, ready: () => void) {
  let pending: BootHandle | null = bootHandle,
    box: HTMLElement | null = null,
    behind: HTMLElement[] = [],
    busy = false;
  const run = () =>
    loadFrame().then(async (m) => {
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
    ready();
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
  void go();
}

function loadApp(): Promise<void> {
  return (appP ??= Promise.all([loadBoot(), ensureAppRest()])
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
          LAYERS.start(look13 ? undefined : home.start(), look13 ? LAYERS_OF_OLD : LAYERS_OF_13);
        };
        frame && needsFrame(history.state) ? void frame.then(openLayers) : openLayers();
      } else if (!layersStarted) {
        layersStarted = true;
        LAYERS.start(undefined, LAYERS_OF_OLD);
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
  startFrameFast(takenBoot, () => {
    if (!layersStarted) {
      layersStarted = true;
      LAYERS.start(undefined, LAYERS_OF_OLD);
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
    void loadFrame()
      .then((m) => (m.needsImmediateTrip() ? m.preloadTrip() : undefined))
      .catch(() => {});
  void loadApp();
}

// Signal the inline start guard before DOMContentLoaded.
root.setAttribute('data-started', '');
