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
import './station3d.ts';
import { map, setTwoFingerTurn } from './app/map.ts';
import * as overlays from './app/overlays.ts';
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
import * as savedPlaces from './app/saved-places-ui.ts';
import { recentOf, recentShortcuts, type RecentShortcut } from './recent-shortcuts.ts';
import { openRecent } from './app/search-history-ui.ts';
import * as tripReminders from './app/trip-reminders.ts';
import * as journeyCopy from './app/journey-copy.ts';
import { sharedIn, sharedPlace, withoutShare, type Shared } from './shared-place.ts';
import * as savedJourneys from './app/saved-journeys-ui.ts';
import { root } from './theme.ts';
import { showToast } from './toast.ts';
import { inputs } from './app/search.ts';
import * as journeyNav from './app/journey-nav.ts';
import { LAYERS } from './layers.ts';
import type { LayerEntry } from './layer-rule.ts';
import { jsonKey } from './store.ts';
import { CLOCK, nowMs } from './now.ts';
import { SEARCH_HISTORY } from './search-history.ts';
import { SAVED_PLACES } from './saved-places.ts';
import * as addonsPage from './extensions/addons-page.ts';
import { startExtensions } from './extensions/runtime.ts';

declare global {
  interface Window {
    map: maplibregl.Map;
    showDestinationJourney: typeof tripEnds.showDestinationJourney;
  }
}

window.map = map;
window.showDestinationJourney = tripEnds.showDestinationJourney;

// ---- Android resume state ----
const RESUME_MAX_AGE = 12 * 3600_000;
const RESUME_REOPENS = new Set(['plan', 'trip', 'follow', 'settings', 'language', 'addons']);
const RESUME_KEY = jsonKey<{ layers: LayerEntry[]; at: number } | null>('resume', {
  clean(saved) {
    const o = saved as { layers?: unknown; at?: unknown } | null;
    if (!o || typeof o.at !== 'number' || !Array.isArray(o.layers)) return undefined;
    const layers = o.layers.filter((l): l is LayerEntry => !!l && typeof l === 'object' && typeof l.k === 'string' && typeof l.id === 'string');
    return layers.length ? { layers, at: o.at } : null;
  },
  default: () => null,
  empty: (k) => !k,
});

function startResume() {
  const cap = (window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor;
  if (!cap?.isNativePlatform?.()) return;
  const keep = () => {
    const mark = history.state?.layers;
    const raw: LayerEntry[] = Array.isArray(mark?.layers) ? mark.layers : [];
    const out: LayerEntry[] = [];
    for (const l of raw) {
      if (l.k === 'step') continue;
      if (!RESUME_REOPENS.has(l.k)) break;
      out.push(l);
    }
    RESUME_KEY.set(out.length ? { layers: out, at: Date.now() } : null);
  };
  LAYERS.onChange(keep);
  addEventListener('pagehide', keep);
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') keep(); });
}

function resumedLayers(): LayerEntry[] | null {
  const q = new URLSearchParams(window.location.search);
  if (!q.has('resume')) return null;
  const nofollow = q.has('nofollow');
  q.delete('resume');
  q.delete('nofollow');
  const s = q.toString();
  history.replaceState(history.state, '', window.location.pathname + (s ? '?' + s : '') + window.location.hash);
  const kept = RESUME_KEY.get();
  if (!kept || Date.now() - kept.at >= RESUME_MAX_AGE) return null;
  return nofollow ? kept.layers.filter((l) => l.k !== 'follow') : kept.layers;
}

// ---- Map controls & dev clock ----
function startMapControls() {
  const locateBtn = document.getElementById('locateBtn')!;
  let asking = false, chipTimer = 0;
  const setAsking = (on: boolean) => { asking = on; locateBtn.setAttribute('aria-busy', String(on)); };
  const centreOn = (ll: LngLat) => {
    vehicleFollow.stopFollowing();
    map.flyTo({ center: ll, zoom: Math.max(map.getZoom(), 16), padding: pill.mapPadding(), speed: 1.4 });
    locateBtn.classList.add('on');
  };
  const locate = async () => {
    if (location.userLngLat && !location.isOutside()) { centreOn(location.userLngLat); return; }
    if (asking) return;
    if (!window.isSecureContext) { showToast('Open this page over HTTPS to use your location.', 6000); return; }
    if (!('geolocation' in navigator)) { showToast('This browser does not support location.', 6000); return; }
    try { if ((await navigator.permissions.query({ name: 'geolocation' })).state === 'denied') { location.sayBlocked(); return; } } catch { /* ignore */ }
    setAsking(true);
    if (window.EARLY_GEO?.start && !window.EARLY_GEO.started) window.EARLY_GEO.start();
    navigator.geolocation.getCurrentPosition((p) => {
      setAsking(false);
      location.recoverWatch();
      location.onPosition(p);
      if (location.isOutside()) showToast('You are outside Switzerland');
      else if (location.userLngLat) centreOn(location.userLngLat);
    }, (e) => {
      setAsking(false);
      if (location.userLngLat && !location.isOutside()) { centreOn(location.userLngLat); return; }
      if (e.code === 1) { location.sayBlocked(); return; }
      showToast(e.code === 3 ? 'Your location could not be found in time. Try again in a moment.' : 'Your location could not be found.', 8000);
    }, { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
  };
  const showClock = () => {
    const on = CLOCK.simulated(), chips = document.querySelectorAll<HTMLButtonElement>('.clock-chip');
    chips.forEach((c) => { c.hidden = !on; });
    if (!on) { clearInterval(chipTimer); chipTimer = 0; return; }
    const t = nowMs(), text = `${swissDayLabel(t, Date.now())} ${swissHm(t)}`;
    chips.forEach((c) => {
      c.querySelector('.clock-chip-text')!.textContent = text;
      c.setAttribute('aria-label', `Simulated time: ${text}. Tap to go back to the real time`);
    });
    if (!chipTimer) chipTimer = setInterval(showClock, 5000);
  };
  const devDate = document.getElementById('devClockDate') as HTMLInputElement;
  const devTime = document.getElementById('devClockTime') as HTMLInputElement;
  const devState = document.getElementById('devClockState')!;
  const t0 = nowMs();
  if (!devDate.value) devDate.value = swissDate(t0);
  if (!devTime.value) devTime.value = swissHm(t0);
  devState.textContent = CLOCK.simulated() ? `Running at ${swissDayLabel(t0, Date.now())} ${swissHm(t0)} (Swiss time).` : '';
  (document.getElementById('devClockStop') as HTMLButtonElement).disabled = !CLOCK.simulated();

  setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn);
  SETTINGS.onChange((patch) => { if ('twoFingerTurn' in patch) setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn); });
  locateBtn.addEventListener('click', () => { void locate(); });
  map.on('movestart', (e) => { if (e.originalEvent) locateBtn.classList.remove('on'); });
  document.addEventListener('click', (e) => { if ((e.target as Element).closest?.('.clock-chip')) CLOCK.stop(); });
  document.getElementById('devClockStart')!.addEventListener('click', () => {
    const at = fromSwiss(devDate.value, devTime.value);
    if (!Number.isFinite(at)) { devState.textContent = 'Choose a date and a time.'; return; }
    CLOCK.start(at);
    window.location.reload();
  });
  document.getElementById('devClockStop')!.addEventListener('click', () => CLOCK.stop());
  const wasSimulated = CLOCK.simulated();
  CLOCK.onChange(() => { if (wasSimulated && !CLOCK.simulated()) window.location.reload(); });
  showClock();
}

// ---- Android recent shortcuts ----
function startRecentShortcuts() {
  const plugin = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: { shortcuts?(o: { items: RecentShortcut[] }): Promise<unknown> } } } }).Capacitor?.Plugins?.AppBridge;
  if (!plugin()?.shortcuts) return;
  let given = '', soon: ReturnType<typeof setTimeout> | undefined;
  const give = () => {
    const p = plugin();
    if (!p?.shortcuts) return;
    const items = recentShortcuts(), key = JSON.stringify(items);
    if (key === given) return;
    given = key;
    p.shortcuts({ items }).catch(() => { if (given === key) given = ''; });
  };
  const giveSoon = () => { clearTimeout(soon); soon = setTimeout(give, 2000); };
  give();
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') { clearTimeout(soon); give(); } });
  SEARCH_HISTORY.KEY.onChange(giveSoon);
  SAVED_PLACES.KEY.onChange(giveSoon);
  SETTINGS.onChange((patch) => { if ('searchHistory' in patch) giveSoon(); });
}

function openShared(shared: Shared) {
  const place = sharedPlace(shared);
  if (!place) { showToast('No place found in what was shared.'); return; }
  if (place.at) { pins.dropPin('to', place.at, place.name); return; }
  const input = inputs.to;
  tripEnds.setField('to', place.q!);
  sheet.uncoverSearch();
  input.focus();
  try { input.setSelectionRange(input.value.length, input.value.length); } catch { /* ignore */ }
  input.dispatchEvent(new Event('input', { bubbles: true }));
}

function keepResultsAboveKeyboard() {
  const vv = window.visualViewport;
  if (!vv) return;
  const known = new Map<number, number>(), TYPES = /^(text|search|email|url|tel|password|number)$/;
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

function cacheMap() {
  if (!('serviceWorker' in navigator) || !window.isSecureContext) return;
  const answered = !!navigator.serviceWorker.controller;
  navigator.serviceWorker.addEventListener('message', (e) => {
    if ((e.data as { newerVersion?: boolean } | null)?.newerVersion) {
      showToast('A newer version of the app is there. Reload the page to use it.', 8000);
    }
  });
  const register = () => {
    navigator.serviceWorker.register('sw.js', { updateViaCache: 'none' }).catch(() => {});
    if (!answered) {
      const url = (performance.getEntriesByType('navigation')[0] as PerformanceNavigationTiming | undefined)?.name ?? window.location.href;
      const build = document.querySelector('script[type="module"][src]')?.getAttribute('src')?.replace(/^.*\//, '') ?? '';
      void navigator.serviceWorker.ready.then((reg) => reg.active?.postMessage({ keepPage: { url, build } })).catch(() => {});
    }
  };
  if (document.readyState === 'complete') register();
  else window.addEventListener('load', register, { once: true });
}

// ---- Boot sequence ----
overlays.startMapView();
menu.start();
overlays.start();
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
journeyCopy.start();
addEventListener('app:stop-following', () => { if (journeyNav.followLayer.isOpen()) journeyNav.followLayer.close(); });
pill.start();
timePicker.start();
keepResultsAboveKeyboard();
cacheMap();
followCam.start();
terrain.start();
vehicleFollow.start();
journeyNav.start();
searchPins.startLineSearch();
startMapControls();
savedPlaces.start();
startRecentShortcuts();
savedJourneys.start();
addonsPage.start();
startExtensions(overlays.firstView);
overlays.firstView.then(() => KANTE.load());
overlays.firstView.then(() => {
  const check = () => { try { checkSwissRules(Date.now()); } catch { /* ignore */ } };
  if ('requestIdleCallback' in window) requestIdleCallback(check, { timeout: 5000 }); else setTimeout(check, 1000);
});

if (!journeyNav.linkInAddress() && new URLSearchParams(window.location.search).get('walk') === 'zurich-hb') {
  tripEnds.setStart({ title: 'Zürich HB · Platform 7', lngLat: [8.53653557, 47.37854424] });
  tripEnds.showDestinationJourney({ title: 'Zürich HB · Platform 16', lngLat: [8.53699590, 47.37925457] }, true);
}

let shortcutAt = 0, shortcutHash = '';
LAYERS.readAddress(10, (url) => {
  const role = savedPlaces.shortcutOf(url.hash);
  const recentId = role ? null : recentOf(url.hash);
  const boardId = role || recentId ? null : platforms.boardOf(url.hash);
  const nearby = !role && !recentId && !boardId && platforms.nearbyBoards(url.hash);
  const shared = role || recentId || boardId || nearby ? null : sharedIn(url.hash, url.search);
  const search = withoutShare(url.search);
  if (search !== url.search) history.replaceState(history.state, '', url.pathname + search + url.hash);
  if ((role || recentId || boardId || nearby || shared) && (url.hash !== shortcutHash || Date.now() - shortcutAt > 1500)) {
    shortcutAt = Date.now();
    shortcutHash = url.hash;
    void overlays.firstView.then(() => {
      if (role) savedPlaces.openShortcut(role);
      else if (recentId) { if (!openRecent(recentId)) showToast('That trip is no longer in your search history.'); }
      else if (boardId) void platforms.openBoardById(boardId).then((ok) => { if (!ok) showToast('That stop is not on the map.'); });
      else if (nearby) void location.whenLocated(5000).then(() => {
        const at = location.userLngLat || (map.getCenter().toArray() as [number, number]);
        return platforms.openNearestBoard(at).then((ok) => { if (!ok) showToast(location.userLngLat ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.'); });
      });
      else openShared(shared!);
    });
  }
  return [];
});

window.__openAppLink = (hash: string) => {
  if (!hash || hash === '#') return;
  shortcutHash = '';
  shortcutAt = 0;
  LAYERS.replaceAddress(hash.startsWith('#') ? hash : '#' + hash);
};

LAYERS.start(resumedLayers());
startResume();
