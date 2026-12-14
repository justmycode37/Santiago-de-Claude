// Start the two slow things before the map library and the event data (about 1.5 MB) have downloaded:
// finding the user's location and fetching the base map style. On a phone each takes a second or more.
import { fetchStyleWithTiles, firstTiles, prefetch, styleFiles, viewTiles } from '../tilejson.ts';
import { swissTileBox } from '../map-border.ts';
import { OUTSIDE } from '../map-outside-source.ts';
import { swissOnly } from '../map-regions.ts';
import { FALLBACK, FALLBACK_ZOOM, SAVED_ZOOM, cleanLocation } from '../map-start.ts';
import { LAST_LOCATION } from '../storage-names.ts';
import { hiddenInDark } from '../map-style.ts';
import { askedFor } from '../extensions/start-time.ts';

/** platforms.bin as the build publishes it, named by its content (platforms-<hash>.bin, scripts/build.mts), and the
 *  worker that reads it (src/app/platforms-worker.ts). */
declare const __PLATFORMS__: string | undefined;
declare const __PLATFORMS_WORKER__: string | undefined;

/** How long the map's first files wait for MapLibre's code at most (on a slow connection, they start meanwhile). */
const MAPLIBRE_WAIT = 4000;

(function () {
  // Location: fixes that come in early wait here until the main script attaches to them
  let latest: GeolocationPosition | null = null; // (the newest fix, for the map's first tiles below)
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
      // A position the phone already has (up to 10 min old) comes back at once; the precise one follows
      navigator.geolocation.getCurrentPosition(fix, () => {}, { enableHighAccuracy: false, maximumAge: 600000, timeout: 4000 });
      watchId = navigator.geolocation.watchPosition(fix, fail, { enableHighAccuracy: true, maximumAge: 5000, timeout: 20000 });
    } catch (e) {}
  };
  geo.restart = () => {
    if (!window.isSecureContext || !navigator.geolocation) return;
    if (watchId !== null) {
      try { navigator.geolocation.clearWatch(watchId); } catch (e) {}
      watchId = null;
    }
    geo.started = false;
    geo.start();
  };
  // On a first visit the introduction asks first: it holds the prompt back (EARLY_GEO.held) and calls
  // EARLY_GEO.start() when it ends (onboarding.ts). If the page's script never opened it (the script did not load,
  // or failed before it got that far; modules have run by DOMContentLoaded), the cover goes and the location is
  // asked for, as without the introduction: the app must still be reachable.
  const html = document.documentElement;
  if (!html.dataset.onboarding) geo.start();
  else document.addEventListener('DOMContentLoaded', () => { if (!geo.held) { delete html.dataset.onboarding; geo.start(); } });

  // Base map style with its two tile sets written in (src/tilejson.ts): saves two round trips before the first tile
  window.EARLY_STYLE = fetchStyleWithTiles('https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json');
  window.EARLY_STYLE.catch(() => {}); // handled where it is used
  // and what the map asks for next, fetched while the page's script starts (src/tilejson.ts): its first tiles, icons
  // and fonts. Only once MapLibre's code is in: until then that is what the connection is needed for.
  let satellite = false, saved: LngLat | null = null;
  try {
    satellite = localStorage.getItem('mapView') === 'satellite'; // its own icons ('mapView', src/app/map-view.ts), the same fonts
    saved = cleanLocation(JSON.parse(localStorage.getItem(LAST_LOCATION) || 'null'));
  } catch (e) {}
  // The view the map draws first: where the phone's location puts it once a fix has come (src/app/location.ts centres
  // the map on the first one in the area the app covers, at zoom 15), else where it opens (src/app/map.ts). None when
  // the address (a link, ?walk=, a layer open before a reload: askedFor()) or the introduction moves it straight away.
  const firstView = () => {
    if (askedFor(location.hash, location.search, history.state) || html.dataset.onboarding) return null;
    // (a fix outside the area the app covers does not move the map: src/app/location.ts onPosition())
    const fix = latest && cleanLocation([latest.coords.longitude, latest.coords.latitude]);
    if (fix) return { center: fix, zoom: SAVED_ZOOM };
    return saved ? { center: saved, zoom: SAVED_ZOOM } : { center: FALLBACK, zoom: FALLBACK_ZOOM };
  };
  const pixelRatio = Math.min(window.devicePixelRatio || 1, 2), dark = html.dataset.theme === 'dark'; // (theme.ts, above)
  // Safari, and every browser on an iPhone (WebKit), downloads a file again when it is asked for a second time while the
  // first download is still on its way (Chrome and Firefox share it). There only the fonts are fetched ahead: the map
  // asks for them only once its first tiles are in and laid out, long after these have come. The tiles and the icons
  // it asks for while these would still be on their way.
  const ua = navigator.userAgent, shared = !/AppleWebKit\//.test(ua) || /(Chrome|Chromium)\//.test(ua);
  // Not when the service worker answers the map's files (a later visit: src/sw/sw.ts): it has them on the device, and
  // each fetch of a font or the icons makes it fetch that file again in the background (measured: no faster with them)
  // (resolves with whether the first tiles were fetched ahead)
  // swisstopo's tiles end at the border, and beyond it the other base map draws (src/map-outside.ts): each one's first
  // tiles on its own side. Roughly, by the box round swisstopo's data (the table of the border itself is the page's:
  // src/map-border.ts): a tile in the box of swisstopo, any other of the outside source, whose tiles' address is read
  // from its TileJSON first (it changes weekly). The map asks for the same addresses (src/map-tiles.ts).
  const inBox = (z: number, x: number, y: number) => { const b = swissTileBox(z); return x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3]; };
  // The TileJSON is asked for now, with the style, when the view the map would open in at this moment needs it: its
  // answer is then in by the time MapLibre's code is, and the tiles go out with swisstopo's. (Asked for only then,
  // the answer was read a second late in Berlin, behind the page's script starting: tools/perf/map-load.mjs.)
  const outsideOf = (view: { center: LngLat; zoom: number }, tiles: string): string[] =>
    viewTiles({ tiles, maxzoom: OUTSIDE.maxzoom }, view.center, view.zoom, innerWidth, innerHeight, (z, x, y) => !inBox(z, x, y));
  const needsOutside = (view: { center: LngLat; zoom: number } | null): view is { center: LngLat; zoom: number } =>
    !!view && !swissOnly() && outsideOf(view, '').length > 0;
  // (given three seconds: a host that takes the request and never answers must not hold swisstopo's first tiles up,
  // which go out with these, nor the platforms' data, which waits for both)
  const outsideAddress = (): Promise<string | undefined> => Promise.race([
    fetch(OUTSIDE.tilejson).then((r) => r.json() as Promise<{ tiles?: string[] }>).then((tj) => tj.tiles?.[0]),
    new Promise<undefined>((done) => setTimeout(done, 3000)),
  ]);
  const viewNow = firstView();
  const addressNow = needsOutside(viewNow) && !satellite && shared && !navigator.serviceWorker?.controller ? outsideAddress() : null;
  addressNow?.catch(() => {}); // handled where it is used
  const outsideFirst = (view: { center: LngLat; zoom: number }): Promise<string[]> => {
    if (!needsOutside(view)) return Promise.resolve([]);
    return (addressNow ?? outsideAddress()).then((tiles) => (tiles ? outsideOf(view, tiles) : [])).catch(() => []);
  };
  // (the TileJSON asked for above is waited for with the style, so that both tile sets' first tiles go out together;
  // a failure there is outsideFirst()'s to answer)
  const mapFiles: Promise<boolean> = navigator.serviceWorker?.controller ? Promise.resolve(false) : Promise.all([window.EARLY_STYLE, mapLibreLoaded(), addressNow?.catch(() => undefined)]).then(([style]) => {
    const view = firstView(), ahead = view && !satellite && shared;
    const tiles = ahead ? firstTiles(style, view.center, view.zoom, innerWidth, innerHeight, dark ? hiddenInDark : undefined, inBox) : [];
    return Promise.all([
      prefetch([...tiles, ...styleFiles(style, { from: view?.zoom ?? FALLBACK_ZOOM, to: view?.zoom ?? SAVED_ZOOM, pixelRatio, sprite: !satellite && shared })]),
      ahead ? outsideFirst(view).then(prefetch) : null,
    ]).then(() => tiles.length > 0);
  }).catch(() => false);

  // The platforms' data (~470 kB, src/app/platforms.ts) is read once the first map view has drawn. Its download starts
  // here, once the first view's own files above are in (its tiles among them), while the page's script and the map
  // start (the phone's processor is busy then, the connection not), with the worker that reads it; the page takes
  // the answer (EARLY_PLATFORMS: one request, also in Safari), and reading it still waits for the first view. Only when
  // the first tiles were fetched ahead: else (Safari, the satellite view, a link, the introduction, a later visit with
  // the service worker) the map is still asking for its own then, and the data waits for the first view as before.
  // Not when the page's script asked for it first (it sets EARLY_PLATFORMS to null). And not before the page's script
  // has run (DOMContentLoaded): measured, started as soon as the first tiles were in, it held up the first view's last
  // steps a little; from there, the data is as early (both ~0.6 s sooner than after the first view).
  const scriptRun = new Promise<void>((done) => (document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', () => done(), { once: true }) : done()));
  void Promise.all([mapFiles, scriptRun]).then(([ahead]) => {
    if (!ahead || window.EARLY_PLATFORMS !== undefined) return;
    window.EARLY_PLATFORMS = fetch(typeof __PLATFORMS__ === 'string' ? __PLATFORMS__ : 'platforms.bin', { priority: 'low' } as RequestInit);
    window.EARLY_PLATFORMS.catch(() => {}); // (the page's script fetches it again then)
    // the worker that reads it: its script in the browser's cache by the time it is started
    if (typeof __PLATFORMS_WORKER__ === 'string') fetch(__PLATFORMS_WORKER__, { priority: 'low' } as RequestInit).then((r) => r.arrayBuffer()).catch(() => {});
  });

  /** Resolves once MapLibre's code (index.html preloads it) has downloaded, or after MAPLIBRE_WAIT ms at most. */
  function mapLibreLoaded(): Promise<void> {
    return new Promise((done) => {
      const isIt = (e: PerformanceEntry) => /\/maplibre-gl\.mjs$/.test(e.name);
      try {
        const seen = new PerformanceObserver((list) => { if (list.getEntries().some(isIt)) { seen.disconnect(); done(); } });
        seen.observe({ type: 'resource', buffered: true });
      } catch (e) { done(); }
      setTimeout(done, MAPLIBRE_WAIT);
    });
  }
})();
