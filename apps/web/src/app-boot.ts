import * as nowForget from './now-forget.ts';
import './map-layers.ts';
import { SETTINGS } from './settings.ts';
import './walk-pace.ts';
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
import { mapCover } from './app/map-cover.ts';
import * as pill from './app/pill.ts';
import * as followCam from './app/follow-cam.ts';
import * as scenery from './app/scenery.ts';
import * as vehicleFollow from './app/vehicle-follow.ts';
import * as hereFollow from './app/here-follow.ts';
import * as savedPlaces from './app/saved-places-ui.ts';
import { openRecent } from './app/search-history-ui.ts';
import * as journeyActions from './app/journey-actions.ts';
import * as mapKeep from './app/map-keep.ts';
import { sharedIn, sharedPlace, withoutShare, type Shared } from './shared-journey.ts';
import * as home from './app/home.ts';
import { LAYERS_OF_13, LAYERS_OF_OLD } from './shell/look.ts';
import { setBootHandle, startFrame } from './shell/start.ts';
import * as lastWayHome from './app/last-way-home.ts';
import * as follow from './app/follow.ts';
import * as ownRide from './app/own-ride.ts';
import * as ownVehicle from './app/own-vehicle.ts';
import { reloadAction, showToast } from './toast.ts';
import { buildOf, updateWatcher } from './app-update.ts';
import { inputs } from './app/search.ts';
import * as journeyNav from './app/journey-nav.ts';
import { LAYERS } from './layers.ts';
import { CLOCK, nowMs } from './now.ts';
import { recentOf } from './saved-places.ts';
import { load, reloadNote } from './lazy.ts';
import { EXTENSIONS, startExtensions } from './extensions/runtime.ts';
import { root } from './theme.ts';
import { registerAppActions } from './app/app-bridge.ts';
import { hideWayOnMap, showWayOnMap } from './app/now-way-map.ts';
import { showStation } from './app/levels/places.ts';
import { in3D, on3D, set3D } from './app/map13-camera.ts';
import type { MapEngine } from './map-engine/map-engine.ts';

export { home, LAYERS, LAYERS_OF_13, LAYERS_OF_OLD, setBootHandle, startFrame };

declare global {
  interface Window {
    map: MapEngine;
    showDestinationJourney: typeof tripEnds.showDestinationJourney;
  }
}
Object.assign(window, { map, showDestinationJourney: tripEnds.showDestinationJourney });
const byId = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
KANTE.onTimetableOnly(() => showToast('No connection to the server: times by the timetable, without delays', 7000));
function startMapControls() {
  const locateBtn = byId('locateBtn'),
    devDate = byId<HTMLInputElement>('devClockDate'),
    devTime = byId<HTMLInputElement>('devClockTime');
  const devState = byId('devClockState'),
    devStop = byId<HTMLButtonElement>('devClockStop'),
    fmtClock = (t: number) => `${swissDayLabel(t, Date.now())} ${swissHm(t)}`;
  let asking = false,
    chipTimer = 0;
  const setAsking = (on: boolean) => locateBtn.setAttribute('aria-busy', String((asking = on)));
  const centreOn = (ll: LngLat) => (
    vehicleFollow.stopFollowing(),
    // (under way the map goes along with the trip: follow-cam.ts)
    document.body.classList.contains('following')
      ? void map.fly({ center: ll, zoom: Math.max(map.zoom, 16), room: mapCover() })
      : hereFollow.begin(ll)
  );
  const centreIfIn = () => ((here) => !!here && !location.isOutside() && (centreOn(here), true))(location.hereNow());
  const locate = async () => {
    if (hereFollow.hereFollowing() !== 'off') return hereFollow.turn();
    if (centreIfIn() || asking) return;
    const err = !window.isSecureContext
      ? 'Open this page over HTTPS to use your location.'
      : !('geolocation' in navigator)
        ? 'This browser does not support location.'
        : '';
    if (err) return void showToast(err, 6000);
    try {
      if ((await navigator.permissions.query({ name: 'geolocation' })).state === 'denied') return location.sayBlocked();
      location.recoverWatch();
    } catch {}
    setAsking(true);
    if (window.EARLY_GEO?.start && !window.EARLY_GEO.started) window.EARLY_GEO.start();
    location.requestPosition(
      (p) => {
        setAsking(false);
        location.onPosition(p);
        location.isOutside() ? showToast('You are outside Switzerland') : centreIfIn();
      },
      (e) => {
        setAsking(false);
        if (e.code === 1) return location.onPositionError(e);
        if (centreIfIn()) return;
        showToast(
          e.code === 3
            ? 'Your location could not be found in time. Try again in a moment.'
            : 'Your location could not be found.',
          8000,
        );
      },
      { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 },
    );
  };
  const showClock = () => {
    const on = CLOCK.simulated(),
      text = on ? fmtClock(nowMs()) : '';
    document
      .querySelectorAll<HTMLButtonElement>('.clock-chip')
      .forEach(
        (c) =>
          Object.assign(c, { hidden: !on }) &&
          on &&
          ((c.querySelector('.clock-chip-text')!.textContent = text),
          c.setAttribute('aria-label', `Simulated time: ${text}. Tap to go back to the real time`)),
      );
    chipTimer = on ? chipTimer || setInterval(showClock, 5000) : (clearInterval(chipTimer), 0);
  };
  const t0 = nowMs(),
    wasSim = CLOCK.simulated();
  [devDate.value, devTime.value, devState.textContent, devStop.disabled] = [
    devDate.value || swissDate(t0),
    devTime.value || swissHm(t0),
    wasSim ? `Running at ${fmtClock(t0)} (Swiss time).` : '',
    !wasSim,
  ];
  setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn);
  SETTINGS.onChange((patch) => 'twoFingerTurn' in patch && setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn));
  locateBtn.addEventListener('click', () => void locate());
  hereFollow.start(locateBtn);
  document.addEventListener('click', (e) => (e.target as Element).closest?.('.clock-chip') && CLOCK.stop());
  byId('devClockStart').addEventListener('click', () =>
    ((at) =>
      Number.isFinite(at)
        ? (CLOCK.start(at), window.location.reload())
        : (devState.textContent = 'Choose a date and a time.'))(fromSwiss(devDate.value, devTime.value)),
  );
  devStop.addEventListener('click', () => CLOCK.stop());
  CLOCK.onChange(() => wasSim && !CLOCK.simulated() && window.location.reload());
  showClock();
}
function openShared(shared: Shared) {
  const place = sharedPlace(shared),
    input = inputs.to;
  if (!place) return void showToast('No place found in what was shared.');
  if (place.at) return pins.dropPin('to', place.at, place.name);
  tripEnds.setField('to', place.q!);
  sheet.uncoverSearch();
  input.focus();
  try {
    input.setSelectionRange(input.value.length, input.value.length);
  } catch {}
  input.dispatchEvent(new Event('input', { bubbles: true }));
}
function keepResultsAboveKeyboard() {
  const vv = window.visualViewport;
  if (!vv) return;
  const known = new Map<number, number>(),
    TYPES = /^(text|search|email|url|tel|password|number)$/;
  const place = () => {
    root.style.setProperty('--vvh', Math.round(vv.height + vv.offsetTop) + 'px');
    const a = document.activeElement,
      w = innerWidth,
      h = innerHeight;
    if (
      !(a instanceof HTMLTextAreaElement || (a instanceof HTMLInputElement && TYPES.test(a.type))) ||
      h > (known.get(w) ?? 0)
    )
      known.set(w, h);
    root.style.setProperty('--fullh', known.get(w) + 'px');
  };
  ['resize', 'scroll'].forEach((ev) => vv.addEventListener(ev, place));
  place();
}
const updates = updateWatcher({
  running: buildOf(document.querySelector('script[type="module"][src]')?.getAttribute('src') ?? ''),
  hidden: () => document.hidden,
  following: () => document.body.classList.contains('following'),
  now: Date.now,
  fetchPage: () => fetch(new URL('.', document.baseURI), { cache: 'no-cache' }).then((r) => (r.ok ? r.text() : '')),
  offer: () => showToast('A newer version of the app is there. Reload the page to use it.', 8000, reloadAction()),
});
document.addEventListener('visibilitychange', () => (document.hidden ? updates.hide() : updates.visible()));
interface Subpage {
  start(layer: { open(p?: { h?: string }): void; close(): void }): void;
  show(open: boolean): void;
}
/** A page of Settings with a file of its own: loaded as Settings opens, and then its row's own. */
function startSubpageLazy(kind: string, button: string, name: string, fetchPage: () => Promise<Subpage>) {
  let mod: Subpage | null = null,
    loading: Promise<Subpage> | null = null,
    wantOpen = false;
  const settingsPage = byId('settingsPage');
  const layer = LAYERS.kind(kind, {
    close: () => {
      wantOpen = false;
      mod?.show(false);
    },
    reopen: () => {
      const settings = SETTINGS.opening();
      if (!settings) return false;
      wantOpen = true;
      mod && settingsPage.classList.contains('open')
        ? mod.show(true)
        : void settings.then(
            () =>
              ensure().then(
                (m) => wantOpen && m.show(true),
                (e) => {
                  if (!wantOpen) return;
                  failed(e);
                  layer.closed(); // (the address names the page: Settings is what is open)
                },
              ),
            () => {},
          );
      return true;
    },
  });
  const failed = (e: unknown) => {
    wantOpen = false;
    const note = reloadNote(e, `to open ${name}`);
    showToast(
      note ?? `Could not open ${name}. Check your connection and try again.`,
      6000,
      note ? reloadAction() : undefined,
    );
  };
  const ensure = () =>
    (loading ??= fetchPage()
      .then((m) => ((mod = m), m.start(layer), m))
      .catch((e) => ((loading = null), Promise.reject(e))));
  byId(button).addEventListener('click', () => {
    if (mod) return;
    wantOpen = true;
    void ensure().then((m) => {
      if (wantOpen && settingsPage.classList.contains('open')) m.show(true), layer.open({ h: `settings/${kind}` });
    }, failed);
  });
  SETTINGS.onOpen(() => void ensure().catch(() => {}));
}
function startSubpagesLazy() {
  startSubpageLazy('addons', 'setAddonsBtn', 'Add-ons', () =>
    load(import.meta.url, () => import('./extensions/addons-page.ts')),
  );
  startSubpageLazy('privacy', 'setPrivacyBtn', 'Privacy', () =>
    load(import.meta.url, () => import('./privacy-page.ts')),
  );
  let onboardingP: Promise<unknown> | null = null;
  const ensureOnboarding = () =>
    (onboardingP ??= load(import.meta.url, () => import('./onboarding.ts')).catch(() => {
      onboardingP = null;
      if (root.dataset.onboarding) {
        delete root.dataset.onboarding;
        if (window.EARLY_GEO) {
          window.EARLY_GEO.held = false;
          window.EARLY_GEO.start();
        }
      }
    }));
  if (root.dataset.onboarding) void ensureOnboarding();
  else SETTINGS.onOpen(() => void ensureOnboarding());
}
let booted = false;
export function bootApp(look13: boolean, swNewer = false) {
  if (booted) return;
  booted = true;
  registerAppActions({
    showDestinationJourney: tripEnds.showDestinationJourney,
    startHere: tripEnds.startHere,
    setRole: savedPlaces.setRole,
    openSaved: journeyNav.openSaved,
    openBoardById: platforms.openBoardById,
    followDeparture: vehicleFollow.followDeparture,
    openPlaceResult: tripEnds.openPlaceResult,
    openField: tripEnds.openField,
    uncoverSearch: sheet.uncoverSearch,
    closeBoard: platforms.closeBoard,
    queueSheet: sheetContent.queueSheet,
    showWay: showWayOnMap,
    hideWay: hideWayOnMap,
    setMapView: overlays.setMapView,
    getMapView: () => overlays.mapView,
    in3D,
    set3D,
    on3D,
    showStation: (key) =>
      void showStation(key).catch((e: unknown) =>
        showToast(reloadNote(e, 'to open the 3D view') ?? 'The station could not be loaded.'),
      ),
    isAddonOn: (id) => EXTENSIONS.isOn(id),
    addonsStarted: () => EXTENSIONS.start(),
  });
  overlays.startMapView();
  [
    overlays,
    location,
    searchPins,
    tripEnds,
    pins,
    platforms,
    liveEngine,
    liveVehicles,
    sheet,
    sheetContent,
    journeyActions,
  ].forEach((m) => m.start());
  [
    () => pill.start(),
    keepResultsAboveKeyboard,
    () => [followCam, scenery, vehicleFollow, journeyNav].forEach((m) => m.start()),
    () => searchPins.startLineSearch(),
    startMapControls,
    () => savedPlaces.start(),
    () => lastWayHome.start(),
    () => [ownVehicle, follow, ownRide].forEach((m) => m.start()),
    startSubpagesLazy,
    () => nowForget.start(SETTINGS),
    () => mapKeep.start(),
  ].forEach((fn) => fn());
  startExtensions(overlays.firstView);
  overlays.firstView.then(() => {
    KANTE.load();
    Station3D.fetchRouter();
    const check = () => {
      try {
        checkSwissRules(Date.now());
      } catch {}
    };
    'requestIdleCallback' in window ? requestIdleCallback(check, { timeout: 5000 }) : setTimeout(check, 1000);
  });
  if (!journeyNav.linkInAddress() && new URLSearchParams(window.location.search).get('walk') === 'zurich-hb') {
    tripEnds.setStart({ title: 'Zürich HB · Platform 7', lngLat: [8.53653557, 47.37854424] });
    tripEnds.showDestinationJourney({ title: 'Zürich HB · Platform 16', lngLat: [8.5369959, 47.37925457] }, true);
  }
  let shortcutAt = 0,
    shortcutHash = '';
  LAYERS.readAddress(10, (url) => {
    const search = withoutShare(url.search),
      h = url.hash;
    if (search !== url.search) history.replaceState(history.state, '', url.pathname + search + h);
    const role = savedPlaces.shortcutOf(h),
      recentId = role ? null : recentOf(h),
      boardId = role || recentId ? null : platforms.boardOf(h);
    const nearby = !role && !recentId && !boardId && platforms.nearbyBoards(h),
      shared = role || recentId || boardId || nearby ? null : sharedIn(h, url.search);
    const run = role
      ? () => savedPlaces.openShortcut(role)
      : recentId
        ? () => !openRecent(recentId) && showToast('That trip is no longer in your search history.')
        : boardId
          ? () => void platforms.openBoardById(boardId).then((ok) => !ok && showToast('That stop is not on the map.'))
          : nearby
            ? () =>
                void location
                  .whenLocated()
                  .then(() =>
                    ((u) =>
                      platforms
                        .openNearestBoard(u || map.center)
                        .then(
                          (ok) =>
                            !ok &&
                            showToast(u ? 'No stop within 1 km of you.' : 'No stop within 1 km of the map’s centre.'),
                        ))(location.hereLately()),
                  )
            : shared
              ? () => openShared(shared)
              : null;
    if (run && (h !== shortcutHash || Date.now() - shortcutAt > 1500)) {
      [shortcutAt, shortcutHash] = [Date.now(), h];
      void overlays.firstView.then(run);
    }
    return [];
  });
  if (look13) KANTE.load();
  if (swNewer) updates.workerSaysNewer();
  if (navigator.serviceWorker)
    navigator.serviceWorker.addEventListener(
      'message',
      (e) => (e.data as { newerVersion?: boolean } | null)?.newerVersion && updates.workerSaysNewer(),
    );
}
