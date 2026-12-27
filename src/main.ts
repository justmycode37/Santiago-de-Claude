import './map-layers.ts';
import './pricing-history.ts';
import { SETTINGS } from './settings.ts';
import './walk-pace.ts';
import './onboarding.ts';
import { KANTE } from './engine.ts';
import { checkSwissRules, fromSwiss, swissDate, swissDayLabel, swissHm } from './swiss-time.ts';
import './engine-departures.ts';
import './engine-journey.ts';
import './live.ts';
import './places.ts';
import { Station3D } from './station3d.ts';
import { map, setTwoFingerTurn } from './app/map.ts';
import * as overlays from './app/overlays.ts';
import * as location from './app/location.ts';
import * as searchPins from './app/search-pins.ts';
import * as tripEnds from './app/trip-ends.ts';
import * as pins from './app/pins.ts';
import * as platforms from './app/platforms.ts';
import * as liveEngine from './app/live-engine.ts';
import * as liveVehicles from './app/live-vehicles.ts';
import * as sheet from './app/sheet.ts';
import * as sheetContent from './app/sheet-content.ts';
import * as pill from './app/pill.ts';
import * as followCam from './app/follow-cam.ts';
import * as terrain from './app/terrain.ts';
import * as vehicleFollow from './app/vehicle-follow.ts';
import * as savedPlaces from './app/saved-places-ui.ts';
import { openRecent } from './app/search-history-ui.ts';
import * as tripReminders from './app/trip-reminders.ts';
import * as journeyActions from './app/journey-actions.ts';
import { sharedIn, sharedPlace, withoutShare, type Shared } from './shared-journey.ts';
import * as home from './app/home.ts';
import { LAYERS_OF_13, LAYERS_OF_OLD, lookIs13 } from './shell/look.ts';
import { keepLookSettings } from './shell/look-settings.ts';
import { startFrame } from './shell/start.ts';
import * as lastWayHome from './app/last-way-home.ts';
import { root } from './theme.ts';
import { reloadAction, showToast } from './toast.ts';
import { buildOf, updateWatcher } from './app-update.ts';
import { inputs } from './app/search.ts';
import * as journeyNav from './app/journey-nav.ts';
import { LAYERS, type LayerEntry } from './layers.ts';
import { jsonKey } from './store.ts';
import { CLOCK, nowMs } from './now.ts';
import { SEARCH_HISTORY } from './search-history.ts';
import { SAVED_PLACES, recentOf, recentShortcuts, type RecentShortcut } from './saved-places.ts';
import * as addonsPage from './extensions/addons-page.ts';
import { startExtensions } from './extensions/runtime.ts';
import { needsFrame, resumable } from './resume.ts';
declare global { interface Window { map: maplibregl.Map; showDestinationJourney: typeof tripEnds.showDestinationJourney } }
type CapGlobal = { Capacitor?: { isNativePlatform?(): boolean; Plugins?: { AppBridge?: { shortcuts?(o: { items: RecentShortcut[] }): Promise<unknown> } } } };
Object.assign(window, { map, showDestinationJourney: tripEnds.showDestinationJourney });
const byId = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const cap = () => (window as unknown as CapGlobal).Capacitor;
const onHide = (fn: () => void) => document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') fn(); });
const RESUME_KEY = jsonKey<{ layers: LayerEntry[]; at: number } | null>('resume', {
  clean(saved) {
    const o = saved as { layers?: unknown; at?: unknown } | null;
    if (!o || typeof o.at !== 'number' || !Array.isArray(o.layers)) return undefined;
    const layers = o.layers.filter((l): l is LayerEntry => !!l && typeof l === 'object' && typeof l.k === 'string' && typeof l.id === 'string');
    return layers.length ? { layers, at: o.at } : null;
  }, default: () => null, empty: (k) => !k,
});
function startResume() {
  if (!cap()?.isNativePlatform?.()) return;
  const keep = () => {
    const out = resumable((Array.isArray(history.state?.layers?.layers) ? history.state.layers.layers : []) as LayerEntry[]);
    RESUME_KEY.set(out.length ? { layers: out, at: Date.now() } : null);
  };
  LAYERS.onChange(keep);
  addEventListener('pagehide', keep);
  onHide(keep);
}
function resumedLayers(): LayerEntry[] | null {
  const q = new URLSearchParams(window.location.search), nofollow = q.has('nofollow'), kept = q.has('resume') ? RESUME_KEY.get() : null;
  if (!q.has('resume')) return null;
  ['resume', 'nofollow'].forEach((k) => q.delete(k));
  history.replaceState(history.state, '', window.location.pathname + (q.toString() ? `?${q}` : '') + window.location.hash);
  return !kept || Date.now() - kept.at >= 12 * 3600_000 ? null : nofollow ? kept.layers.filter((l) => l.k !== 'follow') : kept.layers;
}
function startMapControls() {
  const locateBtn = byId('locateBtn'), devDate = byId<HTMLInputElement>('devClockDate'), devTime = byId<HTMLInputElement>('devClockTime');
  const devState = byId('devClockState'), devStop = byId<HTMLButtonElement>('devClockStop'), fmtClock = (t: number) => `${swissDayLabel(t, Date.now())} ${swissHm(t)}`;
  let asking = false, chipTimer = 0;
  const setAsking = (on: boolean) => locateBtn.setAttribute('aria-busy', String((asking = on)));
  const centreOn = (ll: LngLat) => (vehicleFollow.stopFollowing(),
    map.flyTo({ center: ll, zoom: Math.max(map.getZoom(), 16), padding: pill.mapPadding(), speed: 1.4 }), locateBtn.classList.add('on'));
  const centreIfIn = () => ((here) => !!here && !location.isOutside() && (centreOn(here), true))(location.hereNow());
  const locate = async () => {
    if (centreIfIn() || asking) return;
    const err = !window.isSecureContext ? 'Open this page over HTTPS to use your location.'
      : !('geolocation' in navigator) ? 'This browser does not support location.' : '';
    if (err) return void showToast(err, 6000);
    try { if ((await navigator.permissions.query({ name: 'geolocation' })).state === 'denied') return location.sayBlocked(); } catch {}
    setAsking(true);
    if (window.EARLY_GEO?.start && !window.EARLY_GEO.started) window.EARLY_GEO.start();
    navigator.geolocation.getCurrentPosition((p) => {
      setAsking(false);
      location.recoverWatch();
      location.onPosition(p);
      location.isOutside() ? showToast('You are outside Switzerland') : centreIfIn();
    }, (e) => {
      setAsking(false);
      if (centreIfIn()) return;
      e.code === 1 ? location.sayBlocked()
        : showToast(e.code === 3 ? 'Your location could not be found in time. Try again in a moment.' : 'Your location could not be found.', 8000);
    }, { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
  };
  const showClock = () => {
    const on = CLOCK.simulated(), text = on ? fmtClock(nowMs()) : '';
    document.querySelectorAll<HTMLButtonElement>('.clock-chip').forEach((c) => Object.assign(c, { hidden: !on }) && on &&
      ((c.querySelector('.clock-chip-text')!.textContent = text), c.setAttribute('aria-label', `Simulated time: ${text}. Tap to go back to the real time`)));
    chipTimer = on ? (chipTimer || setInterval(showClock, 5000)) : (clearInterval(chipTimer), 0);
  };
  const t0 = nowMs(), wasSim = CLOCK.simulated();
  [devDate.value, devTime.value, devState.textContent, devStop.disabled] = [
    devDate.value || swissDate(t0), devTime.value || swissHm(t0), wasSim ? `Running at ${fmtClock(t0)} (Swiss time).` : '', !wasSim,
  ];
  setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn);
  SETTINGS.onChange((patch) => 'twoFingerTurn' in patch && setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn));
  locateBtn.addEventListener('click', () => void locate());
  map.on('movestart', (e) => e.originalEvent && locateBtn.classList.remove('on'));
  document.addEventListener('click', (e) => (e.target as Element).closest?.('.clock-chip') && CLOCK.stop());
  byId('devClockStart').addEventListener('click', () => ((at) =>
    Number.isFinite(at) ? (CLOCK.start(at), window.location.reload()) : (devState.textContent = 'Choose a date and a time.'))(fromSwiss(devDate.value, devTime.value)));
  devStop.addEventListener('click', () => CLOCK.stop());
  CLOCK.onChange(() => wasSim && !CLOCK.simulated() && window.location.reload());
  showClock();
}
function startRecentShortcuts() {
  const plugin = () => cap()?.Plugins?.AppBridge;
  if (!plugin()?.shortcuts) return;
  let given = '', soon: ReturnType<typeof setTimeout> | undefined;
  const give = () => {
    const p = plugin(), items = recentShortcuts(), key = JSON.stringify(items);
    if (!p?.shortcuts || key === given) return;
    given = key;
    p.shortcuts({ items }).catch(() => { if (given === key) given = ''; });
  };
  const giveSoon = () => (clearTimeout(soon), (soon = setTimeout(give, 2000)));
  give();
  onHide(() => (clearTimeout(soon), give()));
  [SEARCH_HISTORY.KEY, SAVED_PLACES.KEY].forEach((k) => k.onChange(giveSoon));
  SETTINGS.onChange((patch) => { if ('searchHistory' in patch) giveSoon(); });
}
function openShared(shared: Shared) {
  const place = sharedPlace(shared), input = inputs.to;
  if (!place) return void showToast('No place found in what was shared.');
  if (place.at) return pins.dropPin('to', place.at, place.name);
  tripEnds.setField('to', place.q!);
  sheet.uncoverSearch();
  input.focus();
  try { input.setSelectionRange(input.value.length, input.value.length); } catch {}
  input.dispatchEvent(new Event('input', { bubbles: true }));
}
function keepResultsAboveKeyboard() {
  const vv = window.visualViewport;
  if (!vv) return;
  const known = new Map<number, number>(), TYPES = /^(text|search|email|url|tel|password|number)$/;
  const place = () => {
    root.style.setProperty('--vvh', Math.round(vv.height + vv.offsetTop) + 'px');
    const a = document.activeElement, w = innerWidth, h = innerHeight;
    if (!(a instanceof HTMLTextAreaElement || (a instanceof HTMLInputElement && TYPES.test(a.type))) || h > (known.get(w) ?? 0)) known.set(w, h);
    root.style.setProperty('--fullh', known.get(w) + 'px');
  };
  ['resize', 'scroll'].forEach((ev) => vv.addEventListener(ev, place));
  place();
}
// Back in the foreground after an hour, an installed app asks the server for its page: another build, and a reload is offered.
const updates = updateWatcher({
  running: buildOf(document.querySelector('script[type="module"][src]')?.getAttribute('src') ?? ''),
  hidden: () => document.hidden, following: () => document.body.classList.contains('following'), now: Date.now,
  fetchPage: () => fetch(new URL('.', document.baseURI), { cache: 'no-cache' }).then((r) => (r.ok ? r.text() : '')),
  offer: () => showToast('A newer version of the app is there. Reload the page to use it.', 8000, reloadAction()),
});
document.addEventListener('visibilitychange', () => (document.hidden ? updates.hide() : updates.visible()));
function cacheMap() {
  const sw = navigator.serviceWorker, answered = !!sw?.controller;
  if (!sw || !window.isSecureContext) return;
  sw.addEventListener('message', (e) => (e.data as { newerVersion?: boolean } | null)?.newerVersion && updates.workerSaysNewer());
  const keep = (worker: ServiceWorker | null) => {
    const url = (performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming | undefined)?.name ?? window.location.href;
    const build = document.querySelector('script[type="module"][src]')?.getAttribute('src')?.replace(/^.*\//, '') ?? '';
    worker?.postMessage({ keepPage: { url, build } });
  };
  // (Safari may not show the page a worker that came as it was loading: that worker asks by itself, as it is installed)
  sw.addEventListener('message', (e) => (e.data as { whichPage?: boolean } | null)?.whichPage && keep(e.source as ServiceWorker | null));
  const register = () => {
    // An update brings another worker: the one before it knows only its own version's files, and may be ended before it has kept this page.
    void sw.register('sw.js', { updateViaCache: 'none' }).then((reg) => {
      if (!answered) return;
      reg.addEventListener('updatefound', () => keep(reg.installing));
      keep(reg.installing ?? reg.waiting);
    }, () => {});
    if (!answered) void sw.ready.then((reg) => keep(reg.active)).catch(() => {});
  };
  document.readyState === 'complete' ? register() : addEventListener('load', register, { once: true });
}
overlays.startMapView();
[overlays, location, searchPins, tripEnds, pins, platforms, liveEngine, liveVehicles, sheet, sheetContent, tripReminders, journeyActions].forEach((m) => m.start());
addEventListener('app:stop-following', () => { if (journeyNav.followLayer.isOpen()) journeyNav.followLayer.close(); });
[() => pill.start(), keepResultsAboveKeyboard, cacheMap, () => [followCam, terrain, vehicleFollow, journeyNav].forEach((m) => m.start()),
  () => searchPins.startLineSearch(), startMapControls, () => savedPlaces.start(), () => lastWayHome.start(), startRecentShortcuts, () => addonsPage.start()].forEach((fn) => fn());
startExtensions(overlays.firstView);
overlays.firstView.then(() => {
  KANTE.load();
  Station3D.fetchRouter();
  const check = () => { try { checkSwissRules(Date.now()); } catch {} };
  'requestIdleCallback' in window ? requestIdleCallback(check, { timeout: 5000 }) : setTimeout(check, 1000);
});
if (!journeyNav.linkInAddress() && new URLSearchParams(window.location.search).get('walk') === 'zurich-hb') {
  tripEnds.setStart({ title: 'Zürich HB · Platform 7', lngLat: [8.53653557, 47.37854424] });
  tripEnds.showDestinationJourney({ title: 'Zürich HB · Platform 16', lngLat: [8.53699590, 47.37925457] }, true);
}
let shortcutAt = 0, shortcutHash = '';
LAYERS.readAddress(10, (url) => {
  const search = withoutShare(url.search), h = url.hash;
  if (search !== url.search) history.replaceState(history.state, '', url.pathname + search + h);
  const role = savedPlaces.shortcutOf(h), recentId = role ? null : recentOf(h), boardId = role || recentId ? null : platforms.boardOf(h);
  const nearby = !role && !recentId && !boardId && platforms.nearbyBoards(h), shared = role || recentId || boardId || nearby ? null : sharedIn(h, url.search);
  const run = role ? () => savedPlaces.openShortcut(role)
    : recentId ? () => !openRecent(recentId) && showToast('That trip is no longer in your search history.')
    : boardId ? () => void platforms.openBoardById(boardId).then((ok) => !ok && showToast('That stop is not on the map.'))
    : nearby ? () => void location.whenLocated().then(() => ((u) => platforms.openNearestBoard(u || (map.getCenter().toArray() as [number, number]))
      .then((ok) => !ok && showToast(u ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.')))(location.hereLately()))
    : shared ? () => openShared(shared) : null;
  if (run && (h !== shortcutHash || Date.now() - shortcutAt > 1500)) {
    [shortcutAt, shortcutHash] = [Date.now(), h];
    void overlays.firstView.then(run);
  }
  return [];
});
window.__openAppLink = (h: string) => { if (h && h !== '#') (([shortcutHash, shortcutAt] = ['', 0]), LAYERS.replaceAddress(h.startsWith('#') ? h : '#' + h)); };
const look13 = lookIs13();
keepLookSettings(look13);
if (look13) KANTE.load(); // (Now asks at once; with the old look the map comes first)
const frame = look13 ? startFrame() : null, openLayers = () => LAYERS.start(resumedLayers(), look13 ? undefined : home.start(), look13 ? LAYERS_OF_OLD : LAYERS_OF_13);
frame && needsFrame(history.state) ? void frame.then(openLayers) : openLayers();
startResume();
// The last step: without it src/inline/start-guard.ts says that the page could not start.
root.setAttribute('data-started', '');
