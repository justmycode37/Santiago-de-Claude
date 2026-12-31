import { firstTiles, prefetch } from '../first-tiles.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, cleanLocation } from '../map-style.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { placeSettled } from '../place-kept.ts';
import { askedFor } from '../extensions/start-time.ts';

declare const __PLATFORMS__: string | undefined;
declare const __PLATFORMS_WORKER__: string | undefined;

const html = document.documentElement;
// Said by src/inline/start-guard.ts, which runs before: no location prompt over that message, no map files fetched ahead.
const noMap = !!html.dataset.startFailure;
// Hold the request through onboarding. The application owns the subscription
// after its local policy has loaded. No sensor can run in the inline bundle.
const geo: EarlyGeo = {
  start() {
    if (noMap) return;
    this.held = false;
    this.requested = true;
    this.sync?.();
  },
  restart() {
    this.sync?.(true);
  },
};
window.EARLY_GEO = geo;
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
let satellite = false;
try {
  satellite = localStorage.getItem('mapView') === 'satellite';
} catch {}
const firstView = () => {
  if (askedFor(location.hash, location.search, history.state) || html.dataset.onboarding) return null;
  let saved: LngLat | null = null;
  try {
    saved = cleanLocation(JSON.parse(localStorage.getItem(LAST_LOCATION) || 'null'));
  } catch {}
  return saved ? { center: saved, zoom: SAVED_ZOOM } : { center: FALLBACK, zoom: FALLBACK_ZOOM };
};
const mapFiles: Promise<boolean> =
  noMap || overMap || navigator.serviceWorker?.controller
    ? Promise.resolve(false)
    : placeSettled().then(() => {
        const view = satellite ? null : firstView();
        return !!view && prefetch(firstTiles(view.center, view.zoom, innerWidth, innerHeight)).then(() => true);
      });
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
