import { fetchStyleWithTiles, firstTiles, prefetch, styleFiles } from '../tilejson.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, cleanLocation, hiddenInDark } from '../map-style.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { askedFor } from '../extensions/start-time.ts';

declare const __PLATFORMS__: string | undefined;
declare const __PLATFORMS_WORKER__: string | undefined;

const MAPLIBRE_WAIT = 4000;

(function () {
  let latest: GeolocationPosition | null = null;
  const geo = window.EARLY_GEO = {
    fixes: [], errors: [], on: null,
    attach(onFix, onError) {
      this.on = { onFix, onError };
      this.fixes.splice(0).forEach(onFix);
      this.errors.splice(0).forEach(onError);
    },
  } as Omit<EarlyGeo, 'start'> as EarlyGeo;
  let watchId: number | null = null;
  geo.start = () => {
    if (geo.started || !window.isSecureContext || !navigator.geolocation) return;
    geo.started = true;
    const fix = (p: GeolocationPosition) => { latest = p; if (geo.on) geo.on.onFix(p); else geo.fixes.push(p); };
    const fail = (e: GeolocationPositionError) => (geo.on ? geo.on.onError(e) : geo.errors.push(e));
    try {
      navigator.geolocation.getCurrentPosition(fix, () => {}, { enableHighAccuracy: false, maximumAge: 600000, timeout: 4000 });
      watchId = navigator.geolocation.watchPosition(fix, fail, { enableHighAccuracy: true, maximumAge: 5000, timeout: 20000 });
    } catch {}
  };
  geo.restart = () => {
    if (!window.isSecureContext || !navigator.geolocation) return;
    if (watchId !== null) {
      try { navigator.geolocation.clearWatch(watchId); } catch {}
      watchId = null;
    }
    geo.started = false;
    geo.start();
  };

  const html = document.documentElement;
  if (!html.dataset.onboarding) geo.start();
  else document.addEventListener('DOMContentLoaded', () => { if (!geo.held) { delete html.dataset.onboarding; geo.start(); } });

  window.EARLY_STYLE = fetchStyleWithTiles('https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json');
  window.EARLY_STYLE.catch(() => {});
  let satellite = false, saved: LngLat | null = null;
  try {
    satellite = localStorage.getItem('mapView') === 'satellite';
    saved = cleanLocation(JSON.parse(localStorage.getItem(LAST_LOCATION) || 'null'));
  } catch {}
  const firstView = () => {
    if (askedFor(location.hash, location.search, history.state) || html.dataset.onboarding) return null;
    const fix = latest && cleanLocation([latest.coords.longitude, latest.coords.latitude]);
    if (fix) return { center: fix, zoom: SAVED_ZOOM };
    return saved ? { center: saved, zoom: SAVED_ZOOM } : { center: FALLBACK, zoom: FALLBACK_ZOOM };
  };
  const pixelRatio = Math.min(window.devicePixelRatio || 1, 2), dark = html.dataset.theme === 'dark';
  const ua = navigator.userAgent, shared = !/AppleWebKit\//.test(ua) || /(Chrome|Chromium)\//.test(ua);
  const mapFiles: Promise<boolean> = navigator.serviceWorker?.controller ? Promise.resolve(false) : Promise.all([window.EARLY_STYLE, mapLibreLoaded()]).then(([style]) => {
    const view = firstView();
    const tiles = view && !satellite && shared ? firstTiles(style, view.center, view.zoom, innerWidth, innerHeight, dark ? hiddenInDark : undefined) : [];
    return prefetch([...tiles, ...styleFiles(style, { from: view?.zoom ?? FALLBACK_ZOOM, to: view?.zoom ?? SAVED_ZOOM, pixelRatio, sprite: !satellite && shared })])
      .then(() => tiles.length > 0);
  }).catch(() => false);

  const scriptRun = new Promise<void>((done) => (document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', () => done(), { once: true }) : done()));
  void Promise.all([mapFiles, scriptRun]).then(([ahead]) => {
    if (!ahead || window.EARLY_PLATFORMS !== undefined) return;
    window.EARLY_PLATFORMS = fetch(typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin', { priority: 'low' } as RequestInit);
    window.EARLY_PLATFORMS.catch(() => {});
    if (typeof __PLATFORMS_WORKER__ === 'string') fetch(__PLATFORMS_WORKER__, { priority: 'low' } as RequestInit).then((r) => r.arrayBuffer()).catch(() => {});
  });

  function mapLibreLoaded(): Promise<void> {
    return new Promise((done) => {
      const isIt = (e: PerformanceEntry) => /\/maplibre-gl\.mjs$/.test(e.name);
      try {
        const seen = new PerformanceObserver((list) => { if (list.getEntries().some(isIt)) { seen.disconnect(); done(); } });
        seen.observe({ type: 'resource', buffered: true });
      } catch { done(); }
      setTimeout(done, MAPLIBRE_WAIT);
    });
  }
})();
