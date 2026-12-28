import { fetchStyleWithTiles, firstTiles, prefetch, styleFiles } from '../tilejson.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, STYLE_URL, cleanLocation, hiddenInDark } from '../map-style.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { askedFor } from '../extensions/start-time.ts';

declare const __PLATFORMS__: string | undefined;
declare const __PLATFORMS_WORKER__: string | undefined;

const html = document.documentElement;
// Said by src/inline/start-guard.ts, which runs before: no location prompt over that message, no map files fetched ahead.
const noMap = !!html.dataset.startFailure;
let latest: GeolocationPosition | null = null,
  watchId: number | null = null;
const geo = (window.EARLY_GEO = {
  fixes: [],
  errors: [],
  on: null,
  attach(onFix, onError) {
    this.on = { onFix, onError };
    this.fixes.splice(0).forEach(onFix);
    this.errors.splice(0).forEach(onError);
  },
} as Omit<EarlyGeo, 'start'> as EarlyGeo);
geo.start = () => {
  if (noMap || geo.started || !window.isSecureContext || !navigator.geolocation) return;
  geo.started = true;
  const fix = (p: GeolocationPosition) => {
    latest = p;
    if (geo.on) geo.on.onFix(p);
    else geo.fixes.push(p);
  };
  const fail = (e: GeolocationPositionError) => (geo.on ? geo.on.onError(e) : geo.errors.push(e));
  try {
    navigator.geolocation.getCurrentPosition(fix, () => {}, {
      enableHighAccuracy: false,
      maximumAge: 600000,
      timeout: 4000,
    });
    watchId = navigator.geolocation.watchPosition(fix, fail, {
      enableHighAccuracy: true,
      maximumAge: 5000,
      timeout: 20000,
    });
  } catch {}
};
geo.restart = () => {
  if (!window.isSecureContext || !navigator.geolocation) return;
  if (watchId !== null) {
    try {
      navigator.geolocation.clearWatch(watchId);
    } catch {}
    watchId = null;
  }
  geo.started = false;
  geo.start();
};
if (!html.dataset.onboarding) geo.start();
else
  document.addEventListener('DOMContentLoaded', () => {
    if (geo.held) return;
    delete html.dataset.onboarding;
    geo.start();
  });

// The new look's page Now lies over the map (but on the desktop: src/shell/pages.ts): keep network/CPU clear for CSS + main.js until first paint.
const overMap =
  !!html.dataset.look &&
  innerWidth < 1000 &&
  !noMap &&
  !html.dataset.onboarding &&
  !askedFor(location.hash, location.search, history.state);
const afterPaint = (fn: () => void) => {
  const go = () => requestAnimationFrame(() => setTimeout(fn, 0));
  document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', go, { once: true }) : go();
};
window.EARLY_STYLE = noMap
  ? new Promise(() => {})
  : overMap
    ? new Promise((res, rej) => afterPaint(() => fetchStyleWithTiles(STYLE_URL).then(res, rej)))
    : fetchStyleWithTiles(STYLE_URL);
window.EARLY_STYLE.catch(() => {});
let satellite = false,
  saved: LngLat | null = null;
try {
  satellite = localStorage.getItem('mapView') === 'satellite';
  saved = cleanLocation(JSON.parse(localStorage.getItem(LAST_LOCATION) || 'null'));
} catch {}
const firstView = () => {
  if (askedFor(location.hash, location.search, history.state) || html.dataset.onboarding) return null;
  const fix = latest && cleanLocation([latest.coords.longitude, latest.coords.latitude]);
  return fix
    ? { center: fix, zoom: SAVED_ZOOM }
    : saved
      ? { center: saved, zoom: SAVED_ZOOM }
      : { center: FALLBACK, zoom: FALLBACK_ZOOM };
};
const mapLibreLoaded = () =>
  new Promise<void>((done) => {
    try {
      const seen = new PerformanceObserver((list) => {
        if (!list.getEntries().some((e) => /\/maplibre-gl\.mjs$/.test(e.name))) return;
        seen.disconnect();
        done();
      });
      seen.observe({ type: 'resource', buffered: true });
    } catch {
      done();
    }
    setTimeout(done, 4000);
  });
const pixelRatio = Math.min(window.devicePixelRatio || 1, 2),
  dark = html.dataset.theme === 'dark';
const shared = !/AppleWebKit\//.test(navigator.userAgent) || /(Chrome|Chromium)\//.test(navigator.userAgent);
const mapFiles: Promise<boolean> =
  overMap || navigator.serviceWorker?.controller
    ? Promise.resolve(false)
    : Promise.all([window.EARLY_STYLE, mapLibreLoaded()])
        .then(([style]) => {
          const view = firstView();
          const tiles =
            view && !satellite && shared
              ? firstTiles(style, view.center, view.zoom, innerWidth, innerHeight, dark ? hiddenInDark : undefined)
              : [];
          return prefetch([
            ...tiles,
            ...styleFiles(style, {
              from: view?.zoom ?? FALLBACK_ZOOM,
              to: view?.zoom ?? SAVED_ZOOM,
              pixelRatio,
              sprite: !satellite && shared,
            }),
          ]).then(() => tiles.length > 0);
        })
        .catch(() => false);
const scriptRun = new Promise<void>((done) =>
  document.readyState === 'loading'
    ? document.addEventListener('DOMContentLoaded', () => done(), { once: true })
    : done(),
);
void Promise.all([mapFiles, scriptRun]).then(([ahead]) => {
  if (window.EARLY_PLATFORMS !== undefined) return;
  if (ahead) platformsAhead('low');
  else if (overMap && !navigator.serviceWorker?.controller) {
    const idle = () => {
      if (window.EARLY_PLATFORMS !== undefined) return;
      const run = () => {
        if (window.EARLY_PLATFORMS === undefined) platformsAhead('low');
      };
      'requestIdleCallback' in window ? requestIdleCallback(run, { timeout: 2500 }) : setTimeout(run, 1500);
    };
    document.readyState === 'complete' ? idle() : addEventListener('load', idle, { once: true });
  }
});
function platformsAhead(priority: 'low' | 'auto') {
  window.EARLY_PLATFORMS = fetch(typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin', {
    priority,
  } as RequestInit);
  window.EARLY_PLATFORMS.catch(() => {});
  if (typeof __PLATFORMS_WORKER__ === 'string')
    fetch(__PLATFORMS_WORKER__, { priority } as RequestInit)
      .then((r) => r.arrayBuffer())
      .catch(() => {});
}
