// The page's script: index.html loads it as a module, after the plain scripts above it (translate.js, maplibre,
// config.js, the station index), which it uses through window.
//
// 1. The modules beside the page's own, in the order they have always run. Each does its work as it loads (the
//    settings page builds itself, the introduction opens on a first visit…), so the order matters: each of them
//    imports only modules above it, or modules that do nothing as they load (toast.ts, theme.ts, map-style.ts).
import * as resume from './app/resume.ts';
import './map-layers.ts';
import './pricing-history.ts';
import './settings.ts';
import './walk-pace.ts';
import './onboarding.ts';
import { KANTE } from './engine.ts';
import { checkSwissRules } from './swiss-time.ts';
import './engine-departures.ts';
import './engine-journey.ts';
import './live.ts';
import './places.ts';
import './station3d.ts';
// 2. The parts of the page (src/app/). They import from each other what they use, both ways, so they load in the
//    order their imports ask for, not in a fixed one. That is why none of them does anything as it loads beyond
//    making its own elements and objects: what each does when the page starts (listeners, the first requests) is
//    in its start(), called below one after the other in the order the page has always started them. The map
//    comes first: map.ts imports nothing of the page and makes the map as it loads.
import './app/map.ts';
import * as mapView from './app/map-view.ts';
import * as overlays from './app/overlays.ts';
import * as disruptions from './app/disruptions-ui.ts';
import * as menu from './app/menu.ts';
import * as location from './app/location.ts';
import * as searchPins from './app/search-pins.ts';
import * as tripEnds from './app/trip-ends.ts';
import * as pins from './app/pins.ts';
import * as platforms from './app/platforms.ts';
import * as sprites from './app/sprites.ts';
import * as liveEngine from './app/live-engine.ts';
import * as liveVehicles from './app/live-vehicles.ts';
import * as sheet from './app/sheet.ts';
import * as sheetContent from './app/sheet-content.ts';
import * as pill from './app/pill.ts';
import * as timePicker from './app/time-picker.ts';
import * as followCam from './app/follow-cam.ts';
import * as terrain from './app/terrain.ts';
import * as vehicleFollow from './app/vehicle-follow.ts';
import * as mapControls from './app/map-controls.ts';
import * as savedPlaces from './app/saved-places-ui.ts';
import * as sharedPlaceUi from './app/shared-place-ui.ts';
import * as recentShortcuts from './app/recent-shortcuts.ts';
import { recentOf } from './recent-shortcuts.ts';
import { boardOf, nearbyBoards } from './app/board-widget.ts';
import { openRecent } from './app/search-history-ui.ts';
import * as tripReminders from './app/trip-reminders.ts';
import * as webPush from './app/web-push.ts';
import { shownJourney } from './app/journey-actions.ts';
import { sharedJourneyUrl } from './shared-journey.ts';
import * as journeyCopy from './app/journey-copy.ts';
import { sharedIn, withoutShare } from './shared-place.ts';
import * as savedJourneys from './app/saved-journeys-ui.ts';
import * as favouriteStops from './app/favourite-stops-ui.ts';
import * as liveShare from './app/live-share-ui.ts';
import * as offlineTimetables from './app/offline-timetables.ts';
import { map } from './app/map.ts';
import { root } from './theme.ts';
import { showToast } from './toast.ts';
import { showDestinationJourney } from './app/trip-ends.ts';
import * as journeyNav from './app/journey-nav.ts';
import { followLayer, linkInAddress } from './app/journey-nav.ts';
import { LAYERS } from './layers.ts';
import { NEARBY_OPEN_M, plainOpen, shouldShowNearby } from './nearby-open.ts';
import { SETTINGS } from './settings.ts';
import { ONBOARDING_KEY } from './onboarding.ts';
// 3. The add-ons (src/extensions/, docs/extensions.md): the host and the Add-ons page are here; each add-on's own code
//    is a file of its own, loaded while it is installed and on once the first map view has drawn (or at once when the
//    page is tapped first or its address asks for more than the map: startExtensions() below). Nothing of the page
//    imports an add-on's code: it reaches the page only through the extension points.
import * as addonsPage from './extensions/addons-page.ts';
import { startExtensions } from './extensions/runtime.ts';

declare global {
  interface Window {
    /** The map, and a journey to a place: for the screen recordings (demo/pitch-video/capture/), which call them. */
    map: maplibregl.Map;
    showDestinationJourney: typeof showDestinationJourney;
  }
}
window.map = map;
window.showDestinationJourney = showDestinationJourney;

mapView.start();
menu.start();
overlays.start();
disruptions.start();
location.start();
searchPins.start();
tripEnds.start();
pins.start();
platforms.start();
sprites.start();
liveEngine.start();
liveVehicles.start();
sheet.start();
sheetContent.start();
tripReminders.start();
// (a notification's tap opens the journey's link: the one its history entry has, journey-nav.ts)
webPush.start(() => { const s = shownJourney(); return s ? new URL(sharedJourneyUrl(window.location.href, s)).hash : ''; });
journeyCopy.start();
// the trip's notification's "Stop following" (the Android app: trip-reminders.ts): as Back from following
addEventListener('app:stop-following', () => { if (followLayer.isOpen()) followLayer.close(); });
pill.start();
timePicker.start();
keepResultsAboveKeyboard();
cacheMap();
followCam.start();
terrain.start();
vehicleFollow.start();
journeyNav.start();
searchPins.startLineSearch();
mapControls.start();
savedPlaces.start();
recentShortcuts.start();
savedJourneys.start();
favouriteStops.start();
liveShare.start(() => sheetContent.queueSheet(), sheetContent.renderSheet, sheetContent.renderFoot);
offlineTimetables.start();
addonsPage.start();
startExtensions(mapView.firstView);
// The engine's client (the API's schema) once the first map view has drawn, unless a call has loaded it before
mapView.firstView.then(() => KANTE.load());
// Swiss time's rules against the browser's time zone data, once the page has time (swiss-time.ts)
mapView.firstView.then(() => {
  const check = () => { try { checkSwissRules(Date.now()); } catch { /* no Zurich zone data: the rules stay */ } };
  if ('requestIdleCallback' in window) requestIdleCallback(check, { timeout: 5000 }); else setTimeout(check, 1000);
});

// A demonstration walk inside Zürich HB (?walk=zurich-hb), unless the address opens a shared journey
if (!linkInAddress() && new URLSearchParams(window.location.search).get('walk') === 'zurich-hb') {
  tripEnds.setStart({ title: 'Zürich HB · Platform 7', lngLat: [8.53653557, 47.37854424] });
  showDestinationJourney({ title: 'Zürich HB · Platform 16', lngLat: [8.53699590, 47.37925457] }, true);
}
// A shortcut on the app's icon ('#go=home', '#go=work': saved-places-ui.ts; '#go=recent&id=…', a recent place or
// trip in the Android app: recent-shortcuts.ts), or a place another app shared
// ('#go=share&…', or an installed app's share target '?title=…&text=…&url=…': shared-place-ui.ts): the trip there
// once the map is there. (An address can be read twice in a moment, as the layers start and settle: one shortcut is
// one trip.) A share target's query is taken out of the address, so a reload does not share it again: also when a
// shortcut or a '#go=share&…' is read instead of it.
let shortcutAt = 0, shortcutHash = '';
// A plain open (no link, shortcut, shared place or ?walk=) is the one that may show the departures near you
const openedPlain = plainOpen(window.location.hash, window.location.search,
  (performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming | undefined)?.type ?? null);
LAYERS.readAddress(10, (url) => {
  const role = savedPlaces.shortcutOf(url.hash);
  const recentId = role ? null : recentOf(url.hash); // (a recent place or trip on the Android app's icon)
  const boardId = role || recentId ? null : boardOf(url.hash); // (the Android app's departures widget)
  const nearby = !role && !recentId && !boardId && nearbyBoards(url.hash); // (the app icon's Departures)
  const shared = role || recentId || boardId || nearby ? null : sharedIn(url.hash, url.search);
  const search = withoutShare(url.search);
  if (search !== url.search) history.replaceState(history.state, '', url.pathname + search + url.hash);
  if ((role || recentId || boardId || nearby || shared) && (url.hash !== shortcutHash || Date.now() - shortcutAt > 1500)) {
    shortcutAt = Date.now();
    shortcutHash = url.hash;
    void mapView.firstView.then(() => {
      if (role) savedPlaces.openShortcut(role);
      else if (recentId) { if (!openRecent(recentId)) showToast('That trip is no longer in your search history.'); }
      else if (boardId) void platforms.openBoardById(boardId).then((ok) => { if (!ok) showToast('That stop is not on the map.'); });
      // (where you are first, a few seconds at most; without it, the map's centre: where you were last)
      else if (nearby) void location.whenLocated(5000).then(() => {
        const at = location.userLngLat || (map.getCenter().toArray() as [number, number]);
        return platforms.openNearestBoard(at).then((ok) => { if (!ok) showToast(location.userLngLat ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.'); });
      });
      else sharedPlaceUi.openShared(shared!);
    });
  }
  return [];
});
// Warm deep links from the Android wrapper (MainActivity.onNewIntent): replace open layers cleanly via LAYERS
// without pushing extra WebView history entries or colliding with an in-flight popstate.
window.__openAppLink = (hash: string) => {
  nearbyTouched = true; // (an app link wins over the board opening by itself)
  if (!hash || hash === '#') return;
  shortcutHash = '';
  shortcutAt = 0;
  LAYERS.replaceAddress(hash.startsWith('#') ? hash : '#' + hash);
};
// Back from here on (src/layers.ts): what the address asks for (a shared journey, #settings…), or after a reload
// what this tab's history entry had open (in the Android app started again by Android: what was open, resume.ts)
LAYERS.start(resume.resumed());
resume.start();
void openNearbyOnOpening();

// Keeps the results above the on-screen keyboard: the list may be as tall as what the keyboard leaves of the screen
// (.search-wrap's max-height). Its own cap, half the screen (.results), is half of the window without the keyboard
// (--fullh): the Android app's view is resized by the keyboard (vh with it), where Chrome only shrinks what is
// visible, and half of what the keyboard leaves would show some three rows. Kept for each width (the phone turned):
// taken while no field that types has the focus (a split screen resizes the window too), and while one has, only
// ever taller (the keyboard put away with Back, the field still focused; a width first seen while typing).
function keepResultsAboveKeyboard() {
  if (window.visualViewport) {
    const vv = window.visualViewport;
    const known = new Map<number, number>(); // the window's height without the keyboard, by its width
    const TYPES = /^(text|search|email|url|tel|password|number)$/; // (the fields that open the keyboard)
    const typing = () => { const a = document.activeElement; return a instanceof HTMLTextAreaElement || (a instanceof HTMLInputElement && TYPES.test(a.type)); };
    const place = () => {
      root.style.setProperty('--vvh', Math.round(vv.height + vv.offsetTop) + 'px');
      const w = innerWidth, h = innerHeight;
      if (!typing() || h > (known.get(w) ?? 0)) known.set(w, h);
      root.style.setProperty('--fullh', known.get(w) + 'px');
    };
    vv.addEventListener('resize', place);
    vv.addEventListener('scroll', place);
    place();
  }
}
// Keeps the base map on this device: registers the service worker (src/sw/sw.ts → dist/sw.js) that stores
// swisstopo's tiles, satellite photos, fonts and styles, so places already looked at draw at once when you come
// back, also in a later visit. Registered after the page has loaded, so it never competes with the first map view.
function cacheMap() {
  if (!('serviceWorker' in navigator) || !window.isSecureContext) return;
  const answered = !!navigator.serviceWorker.controller; // (the worker answered this page: it keeps it then)
  // started without a connection from the worker's copy, and the server now has a newer version (src/sw/sw.ts)
  navigator.serviceWorker.addEventListener('message', (e) => {
    if ((e.data as { newerVersion?: boolean } | null)?.newerVersion) showToast('A newer version of the app is there. Reload the page to use it.', 8000);
  });
  const register = () => {
    // relative: on GitHub Pages the site is in a folder (/<repo>/), and the worker covers that folder.
    // updateViaCache 'none': a new sw.js is picked up on the next visit, not once the HTTP cache lets go of the old one.
    navigator.serviceWorker.register('sw.js', { updateViaCache: 'none' }).catch(() => {});
    // the first visit: the worker keeps this page for a start without a connection once it is there (src/sw/sw.ts)
    // (the address it was loaded from, and its build: the worker keeps that page only if it is still this one)
    if (!answered) {
      const url = (performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming | undefined)?.name ?? window.location.href;
      const build = document.querySelector('script[type="module"][src]')?.getAttribute('src')?.replace(/^.*\//, '') ?? '';
      void navigator.serviceWorker.ready.then((reg) => reg.active?.postMessage({ keepPage: { url, build } })).catch(() => {});
    }
  };
  if (document.readyState === 'complete') register();
  else window.addEventListener('load', register, { once: true });
}

// Departures near you on opening (Settings › "Departures near you on opening", docs/journeys.md; the decisions are
// nearby-open.ts): a plain, new visit, location already allowed, shows the board of the stop nearest to you, as the app
// icon's Departures does. Once a visit. Anything you do while it waits wins and ends it: a tap, a key, the map moved by
// hand, an app link, a layer opened (also one closed again); so does a layer open as it would come. It waits at most
// five seconds for a usable fix (a stale or coarse first one is waited past), and opens only once the departures are
// in: offline, with the engine down or no stop that close, nothing opens and nothing is said.
let nearbyTouched = false;
async function openNearbyOnOpening() {
  if (!openedPlain || LAYERS.top() || !SETTINGS.prefs().nearbyOnOpen || ONBOARDING_KEY.get() !== 'done' || document.documentElement.dataset.onboarding) return;
  const permission = await navigator.permissions?.query({ name: 'geolocation' }).then((p) => p.state, () => null) ?? null;
  if (permission !== 'granted' || !KANTE?.available()) return; // (without the allowance or the engine there is nothing to wait for)
  const touch = () => { nearbyTouched = true; };
  const kinds = ['pointerdown', 'keydown', 'wheel'] as const;
  for (const k of kinds) addEventListener(k, touch, { capture: true, passive: true });
  const offLayers = LAYERS.onChange(() => { if (LAYERS.top()) touch(); });
  const wanted = () => shouldShowNearby({
    enabled: SETTINGS.prefs().nearbyOnOpen, introDone: ONBOARDING_KEY.get() === 'done' && !document.documentElement.dataset.onboarding,
    layerOpen: !!LAYERS.top(), touched: nearbyTouched || document.body.classList.contains('plan-open'), permission,
    located: true, online: navigator.onLine, engineUp: !!KANTE?.available(),
  });
  try {
    const at = await usableFix(5000);
    await mapView.firstView;
    if (!at || !wanted()) return;
    await platforms.openNearestBoardQuietly(at, NEARBY_OPEN_M, wanted);
  } catch { /* (nothing opens, and nothing is said) */ } finally {
    for (const k of kinds) removeEventListener(k, touch, { capture: true });
    offLayers?.();
  }
}
/** Where you are once a usable fix has come (location.gpsOn(): recent, and closer than 400 m), within `ms`; null when
 *  none did. Its own wait: location.whenLocated() resolves on any first fix (a cached or coarse one too) and, run out,
 *  would tell a trip planned later that no fix is coming. */
function usableFix(ms: number): Promise<LngLat | null> {
  if (location.gpsOn()) return Promise.resolve(location.userLngLat);
  return new Promise((ok) => {
    let done = false;
    const end = (at: LngLat | null) => { if (done) return; done = true; clearTimeout(timer); off(); ok(at); };
    const timer = setTimeout(() => end(location.gpsOn() ? location.userLngLat : null), ms);
    // (a fix's listeners hear it before it is taken: whether it counts, after)
    const off = location.onFix(() => setTimeout(() => { if (location.gpsOn()) end(location.userLngLat); }, 0));
  });
}
