// Application bootstrap: theme, i18n, deep-link routing, live polling, map & UI wiring.
import { ApiError, createApiClient, resolveEngineUrl, type KanteApi } from './api.ts';
import { clear, el, icon } from './dom.ts';
import { formatTime } from './format.ts';
import { PlaceKind, type Journey, type WantedChange } from './gen/kante/v1/engine_pb.js';
import { getLocale, loadLocale, onLocaleChange, t, type Locale } from './i18n.ts';
import { MapController } from './map.ts';
import {
  buildShareUrl,
  parseShareUrl,
  tripFromJourney,
  wantedRidesToEngineParam,
  type SharedPlace,
  type SharedTrip,
} from './share.ts';
import {
  AppStore,
  placeFromProto,
  walkSpeedMetersPerSec,
  type ActiveTab,
  type AppState,
  type PlaceItem,
  type SavedJourney,
  type ThemeSetting,
} from './state.ts';
import { createBoardPanel } from './ui/board.ts';
import { createPlannerPanel } from './ui/planner.ts';
import { createSavedPanel, createSettingsModal } from './ui/saved.ts';
import { createSearchPanel } from './ui/search.ts';

const REFRESH_INTERVAL_MS = 30_000;
const VEHICLES_INTERVAL_MS = 12_000;

function resolveEffectiveTheme(setting: ThemeSetting): 'light' | 'dark' {
  if (setting === 'light' || setting === 'dark') return setting;
  if (typeof window !== 'undefined' && window.matchMedia?.('(prefers-color-scheme: dark)').matches) {
    return 'dark';
  }
  return 'light';
}

function applyTheme(setting: ThemeSetting, map?: MapController | null): 'light' | 'dark' {
  const effective = resolveEffectiveTheme(setting);
  if (typeof document !== 'undefined') {
    document.documentElement.dataset.theme = effective;
  }
  map?.setTheme(effective);
  return effective;
}

function formatWantedChange(change: WantedChange): string {
  const origTime = formatTime(change.dep);
  if (change.depNow !== undefined) {
    return t('Now leaves {1} at {2} instead of {3}', change.stop, formatTime(change.depNow), origTime);
  }
  if (change.lineNow) {
    return t('The {1} from {2} is now line {3}', origTime, change.stop, change.lineNow);
  }
  return t('The {1} from {2} no longer runs.', origTime, change.stop);
}

async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // Fallback below.
  }
  return false;
}

function coordPlace(lat: number, lon: number, id = '', name?: string): PlaceItem {
  return {
    id,
    name: name || id || `${lat.toFixed(4)}, ${lon.toFixed(4)}`,
    lat,
    lon,
    kind: id.startsWith('st:') ? PlaceKind.STATION : PlaceKind.COORD,
  };
}

function toSharedPlace(p: PlaceItem): SharedPlace {
  return { i: p.id || undefined, n: p.name, y: p.lat, x: p.lon };
}

export async function bootstrap(rootEl: HTMLElement): Promise<void> {
  const store = new AppStore();
  const initialEngine = resolveEngineUrl(window.location.search, window.localStorage, window.location.hostname);
  if (initialEngine !== store.getState().settings.engineUrl) {
    store.updateSettings({ engineUrl: initialEngine });
  }
  const api: KanteApi = createApiClient(store.getState().settings.engineUrl);

  let map: MapController | null = null;
  let planAbort: AbortController | null = null;
  let boardAbort: AbortController | null = null;
  let tripAbort: AbortController | null = null;
  let vehiclesAbort: AbortController | null = null;
  let toastTimer: ReturnType<typeof setTimeout> | null = null;
  let mapPopup: HTMLElement | null = null;
  let sheetExpanded = false;

  await loadLocale(store.getState().settings.lang);
  const effectiveTheme = applyTheme(store.getState().settings.theme);

  // Build app shell layout
  clear(rootEl);
  const shell = el('div', { className: 'app-shell' });
  const sidebar = el('aside', { className: 'sidebar' });
  const mapStage = el('main', { className: 'map-stage' });
  const mapContainer = el('div', { className: 'map-canvas', ariaLabel: 'Map' });
  const mapOverlay = el('div', { className: 'map-overlay' });
  const offlineBanner = el('div', { className: 'offline-banner', hidden: true });
  const toastEl = el('div', { className: 'toast', role: 'status', ariaLive: 'polite', hidden: true });
  const modalHost = el('div', { className: 'modal-host' });

  const sheetHandle = el(
    'button',
    {
      type: 'button',
      className: 'sheet-handle',
      ariaLabel: t('Journeys'),
      onClick: () => {
        sheetExpanded = !sheetExpanded;
        sidebar.classList.toggle('is-expanded', sheetExpanded);
      },
    },
    el('span', { className: 'sheet-pill' }),
  );

  const topbar = el('header', { className: 'sidebar-header' });
  const brand = el(
    'div',
    { className: 'brand' },
    el('span', { className: 'brand-mark' }, 'S'),
    el('span', null, 'Santiago'),
  );
  const navTabs = el('nav', { className: 'tab-bar', role: 'tablist' });
  const headerActions = el('div', { className: 'header-actions' });

  topbar.appendChild(brand);
  topbar.appendChild(headerActions);

  const panelBody = el('div', { className: 'sidebar-body' });
  const planView = el('div', { className: 'tab-pane' });
  const boardView = el('div', { className: 'tab-pane', hidden: true });
  const savedView = el('div', { className: 'tab-pane', hidden: true });
  panelBody.appendChild(planView);
  panelBody.appendChild(boardView);
  panelBody.appendChild(savedView);

  sidebar.appendChild(sheetHandle);
  sidebar.appendChild(topbar);
  sidebar.appendChild(navTabs);
  sidebar.appendChild(offlineBanner);
  sidebar.appendChild(panelBody);

  mapStage.appendChild(mapContainer);
  mapStage.appendChild(mapOverlay);
  shell.appendChild(sidebar);
  shell.appendChild(mapStage);
  shell.appendChild(toastEl);
  shell.appendChild(modalHost);
  rootEl.appendChild(shell);

  function notify(message: string, kind: 'info' | 'error' = 'info'): void {
    const id = store.showToast(message, kind);
    if (toastTimer !== null) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => store.clearToast(id), 3200);
  }

  function closeMapPopup(): void {
    mapPopup?.remove();
    mapPopup = null;
  }

  async function requestPlan(
    cursor?: { kind: 'earlier' | 'later'; page: string },
    wantedRides?: string,
  ): Promise<void> {
    const state = store.getState();
    if (!state.origin || !state.destination) return;

    planAbort?.abort();
    const ctl = new AbortController();
    planAbort = ctl;
    store.setPlanLoading(true);

    try {
      const validVias = state.via.filter((v) => v.id || (v.lat !== 0 && v.lon !== 0));
      const res = await api.plan({
        from: state.origin,
        to: state.destination,
        via: validVias.map((place) => ({ place })),
        timeSec: state.options.timeSec,
        arriveBy: state.options.arriveBy,
        modes: state.options.modes,
        stepFree: state.options.stepFree,
        walkSpeed: walkSpeedMetersPerSec(state.settings.walkSpeed),
        page: cursor?.page,
        wantedRides,
        signal: ctl.signal,
      });
      if (ctl.signal.aborted) return;

      const notices: string[] = [];
      if (res.choice?.changes?.length) {
        for (const ch of res.choice.changes) {
          notices.push(formatWantedChange(ch));
        }
      } else if (wantedRides && res.choice && !res.choice.wanted) {
        notices.push(t('The shared connection is no longer offered.'));
      }

      store.setPlanResult({
        journeys: res.journeys,
        walkOnly: res.walkOnly ?? null,
        earlier: res.earlier ?? null,
        later: res.later ?? null,
        realtime: res.realtime,
        notices,
        selectId: res.choice?.wanted ?? res.choice?.best ?? undefined,
        appendMode: cursor ? cursor.kind : 'replace',
      });
    } catch (err) {
      if (ctl.signal.aborted) return;
      const msg =
        err instanceof ApiError && /out of range|no timetable/i.test(err.message)
          ? t('There is no timetable for that day yet.')
          : err instanceof ApiError && err.kind === 'offline'
            ? t('The Kante engine isn’t answering')
            : err instanceof Error
              ? err.message
              : t('The Kante engine isn’t answering');
      store.setPlanError(msg);
    }
  }

  async function refreshJourney(journey: Journey, silent = false): Promise<void> {
    try {
      const planned = store.getPlannedJourney(journey);
      const lastAt = store.getLastRefreshedAt(journey.id);
      const res = await api.refresh([planned], undefined, undefined, [journey], [lastAt]);
      if (res.trips.length > 0 || res.said.length > 0) {
        store.applyJourneyRefresh(journey.id, res.trips, res.said[0], res.realtime);
      }
      if (!res.realtime && !silent) {
        notify(t('Timetable'));
      }
    } catch {
      if (!silent) {
        notify(t('The Kante engine isn’t answering'), 'error');
      }
    }
  }

  async function shareJourney(journey: Journey): Promise<void> {
    const state = store.getState();
    if (!state.origin || !state.destination) return;
    const trip = tripFromJourney(
      journey,
      toSharedPlace(state.origin),
      toSharedPlace(state.destination),
      state.via.filter((v) => v.name).map(toSharedPlace),
      state.options.arriveBy,
    );
    const url = buildShareUrl(window.location.href, trip);
    if (!(await copyText(url))) {
      window.location.hash = new URL(url).hash;
    }
    notify(t('Journey copied'));
  }

  async function loadBoard(station: PlaceItem): Promise<void> {
    store.setActiveTab('board');
    store.setBoardStation(station);
    store.setBoardLoading(true);
    boardAbort?.abort();
    const ctl = new AbortController();
    boardAbort = ctl;

    try {
      const res = await api.departures({ station: station.id, limit: 30, signal: ctl.signal });
      if (ctl.signal.aborted) return;
      store.setBoardData(res);
      map?.centerOn(station.lat, station.lon, 15);
    } catch {
      if (!ctl.signal.aborted) {
        store.setBoardError(t('Departures could not be loaded.'));
      }
    }
  }

  async function inspectTrip(tripId: string, serviceDate: string): Promise<void> {
    tripAbort?.abort();
    const ctl = new AbortController();
    tripAbort = ctl;
    store.setTripLoading(true);
    try {
      const trip = await api.getTrip(tripId, serviceDate, undefined, ctl.signal);
      if (ctl.signal.aborted) return;
      store.setSelectedTrip(trip);
      store.setActiveTab('board');
      map?.setTrip(trip, true);
    } catch {
      if (!ctl.signal.aborted) {
        store.setTripLoading(false);
        notify(t('The Kante engine isn’t answering'), 'error');
      }
    }
  }

  async function locateUser(): Promise<PlaceItem | null> {
    if (!navigator.geolocation) return null;
    try {
      const pos = await new Promise<GeolocationPosition>((resolve, reject) => {
        navigator.geolocation.getCurrentPosition(resolve, reject, {
          enableHighAccuracy: true,
          timeout: 8000,
        });
      });
      const { latitude, longitude } = pos.coords;
      store.setUserLocation({ lat: latitude, lon: longitude });
      map?.setUserLocation({ lat: latitude, lon: longitude });
      map?.centerOn(latitude, longitude, 15);
      try {
        return placeFromProto(await api.reverse(latitude, longitude));
      } catch {
        return coordPlace(latitude, longitude);
      }
    } catch {
      return null;
    }
  }

  async function handleMapClick(lat: number, lon: number): Promise<void> {
    closeMapPopup();
    let place = coordPlace(lat, lon);
    try {
      place = placeFromProto(await api.reverse(lat, lon));
    } catch {
      // Keep coordinate label if offline.
    }

    const chip = (label: string, onClick: () => void) =>
      el('button', { type: 'button', className: 'chip-btn', onClick }, label);

    const setEnd = (role: 'origin' | 'destination') => {
      if (role === 'origin') store.setOrigin(place);
      else store.setDestination(place);
      store.setActiveTab('plan');
      closeMapPopup();
      void requestPlan();
    };

    mapPopup = el(
      'div',
      { className: 'map-popup' },
      el(
        'div',
        { className: 'map-popup-head' },
        el('strong', null, place.name),
        el(
          'button',
          { type: 'button', className: 'icon-btn', ariaLabel: t('Close'), onClick: closeMapPopup },
          icon('close', 14),
        ),
      ),
      el(
        'div',
        { className: 'map-popup-actions' },
        chip(t('From here'), () => setEnd('origin')),
        chip(t('To here'), () => setEnd('destination')),
        place.id.startsWith('st:') ? chip(t('Departures'), () => (closeMapPopup(), void loadBoard(place))) : null,
        chip(t('Save'), () => (store.savePlace(place), closeMapPopup())),
      ),
    );
    mapOverlay.appendChild(mapPopup);
  }

  async function pollVehicles(): Promise<void> {
    if (!store.getState().settings.showVehicles || !map || document.hidden) return;
    if (map.getZoom() < 11) {
      store.setVehicles([]);
      return;
    }
    const bbox = map.getViewportBBox();
    if (!bbox) return;
    vehiclesAbort?.abort();
    const ctl = new AbortController();
    vehiclesAbort = ctl;
    try {
      const res = await api.vehicles(bbox, undefined, ctl.signal);
      if (!ctl.signal.aborted) store.setVehicles(res.vehicles);
    } catch {
      // Silent retry on next interval.
    }
  }

  async function resolveSharedPlace(sp: SharedPlace): Promise<PlaceItem> {
    if (sp.n && sp.y !== undefined && sp.x !== undefined) {
      return coordPlace(sp.y, sp.x, sp.i ?? '', sp.n);
    }
    try {
      return placeFromProto(await api.reverse(sp.y ?? 0, sp.x ?? 0, sp.i));
    } catch {
      return coordPlace(sp.y ?? 0, sp.x ?? 0, sp.i ?? '', sp.n);
    }
  }

  async function applySharedTrip(trip: SharedTrip): Promise<void> {
    const from = await resolveSharedPlace(trip.f);
    const to = await resolveSharedPlace(trip.t);
    const vias = trip.via ? await Promise.all(trip.via.map(resolveSharedPlace)) : [];

    store.setActiveTab('plan');
    store.setOrigin(from);
    store.setDestination(to);
    while (store.getState().via.length > 0) store.removeVia(0);
    for (const v of vias) store.addVia(v);
    store.setRouteOptions({
      timeSec: trip.at ?? null,
      arriveBy: Boolean(trip.ab),
    });

    const wanted = trip.w ? wantedRidesToEngineParam(trip.w) : undefined;
    await requestPlan(undefined, wanted || undefined);
  }

  function handleLocationHash(): void {
    const raw = window.location.hash || window.location.search;
    if (!raw.includes('trip=')) return;
    const parsed = parseShareUrl(window.location.href);
    if (!parsed) {
      notify(t('This shared journey could not be read.'), 'error');
      return;
    }
    void applySharedTrip(parsed);
  }

  // Initialize MapLibre
  map = new MapController(mapContainer, effectiveTheme, {
    onMapClick: (lat, lon) => void handleMapClick(lat, lon),
    onVehicleClick: (tripId, serviceDate) => void inspectTrip(tripId, serviceDate),
    onMoveEnd: () => void pollVehicles(),
  });
  if (!map.isAvailable()) {
    mapOverlay.appendChild(el('div', { className: 'empty-state muted' }, t('Map could not be loaded')));
  }

  // Mount UI components
  const searchPanel = createSearchPanel({
    container: planView,
    store,
    api,
    onLocate: locateUser,
    onRouteChanged: () => void requestPlan(),
  });

  const plannerPanel = createPlannerPanel({
    container: planView,
    store,
    onPlan: (cursor) => void requestPlan(cursor),
    onRefresh: (journey) => void refreshJourney(journey),
    onShare: (journey) => void shareJourney(journey),
    onOpenBoard: (stationId, stationName, lat, lon) => {
      void loadBoard({ id: stationId, name: stationName, lat, lon, kind: PlaceKind.STATION });
    },
  });

  const boardPanel = createBoardPanel({
    container: boardView,
    store,
    api,
    onLoadBoard: (station) => void loadBoard(station),
    onInspectTrip: (tripId, serviceDate) => void inspectTrip(tripId, serviceDate),
  });

  const savedPanel = createSavedPanel({
    container: savedView,
    store,
    onUsePlace: (place, role) => {
      if (role === 'board') {
        void loadBoard(place);
        return;
      }
      store.setActiveTab('plan');
      if (role === 'origin') store.setOrigin(place);
      else store.setDestination(place);
      void requestPlan();
    },
    onOpenSavedJourney: (saved: SavedJourney) => {
      store.setActiveTab('plan');
      store.setOrigin(saved.from);
      store.setDestination(saved.to);
      while (store.getState().via.length > 0) store.removeVia(0);
      for (const v of saved.via) store.addVia(v);
      store.setRouteOptions({ timeSec: saved.dep || null, arriveBy: false });
      const wanted = saved.wanted.length > 0 ? wantedRidesToEngineParam(saved.wanted) : undefined;
      void requestPlan(undefined, wanted);
    },
    onShareSavedJourney: (saved: SavedJourney) => {
      const trip: SharedTrip = {
        v: 1,
        f: toSharedPlace(saved.from),
        t: toSharedPlace(saved.to),
        via: saved.via.length > 0 ? saved.via.map(toSharedPlace) : undefined,
        at: saved.dep || undefined,
        ab: false,
        w: saved.wanted.length > 0 ? saved.wanted : undefined,
      };
      void copyText(buildShareUrl(window.location.href, trip)).then(() => notify(t('Journey copied')));
    },
  });

  const settingsModal = createSettingsModal({
    container: modalHost,
    store,
    onChangeLocale: (locale: Locale) => {
      store.updateSettings({ lang: locale });
      void loadLocale(locale);
    },
    onChangeTheme: (theme: ThemeSetting) => {
      store.updateSettings({ theme });
      applyTheme(theme, map);
    },
    onChangeShowVehicles: (show: boolean) => {
      if (show) void pollVehicles();
      else store.setVehicles([]);
    },
    onResetSettings: () => {
      store.resetSettings();
      applyTheme(store.getState().settings.theme, map);
      if (store.getState().settings.showVehicles) void pollVehicles();
      else store.setVehicles([]);
      void loadLocale(store.getState().settings.lang);
    },
  });

  let lastMappedJourneyId: string | null = null;
  let lastChromeKey = '';

  function renderChrome(state: AppState): void {
    const chromeKey = `${state.activeTab}|${state.settings.showVehicles}|${getLocale()}`;
    if (chromeKey !== lastChromeKey) {
      lastChromeKey = chromeKey;
      clear(headerActions);
      headerActions.appendChild(
        el(
          'button',
          {
            type: 'button',
            className: `icon-btn${state.settings.showVehicles ? ' is-active' : ''}`,
            ariaLabel: t('Live vehicles'),
            title: t('Live vehicles'),
            ariaPressed: state.settings.showVehicles ? 'true' : 'false',
            onClick: () => {
              const next = !state.settings.showVehicles;
              store.updateSettings({ showVehicles: next });
              if (next) void pollVehicles();
              else store.setVehicles([]);
            },
          },
          icon('train', 18),
        ),
      );
      headerActions.appendChild(
        el(
          'button',
          {
            type: 'button',
            className: 'icon-btn',
            ariaLabel: t('Settings'),
            title: t('Settings'),
            onClick: () => store.setSettingsOpen(true),
          },
          icon('settings', 18),
        ),
      );

      const tabs: { id: ActiveTab; label: string }[] = [
        { id: 'plan', label: t('Journeys') },
        { id: 'board', label: t('Departures') },
        { id: 'saved', label: t('Saved') },
      ];
      clear(navTabs);
      for (const tab of tabs) {
        navTabs.appendChild(
          el(
            'button',
            {
              type: 'button',
              role: 'tab',
              className: `tab-btn${state.activeTab === tab.id ? ' is-active' : ''}`,
              ariaSelected: state.activeTab === tab.id ? 'true' : 'false',
              onClick: () => store.setActiveTab(tab.id),
            },
            tab.label,
          ),
        );
      }
    }

    planView.hidden = state.activeTab !== 'plan';
    boardView.hidden = state.activeTab !== 'board';
    savedView.hidden = state.activeTab !== 'saved';

    offlineBanner.hidden = !state.offline;
    offlineBanner.textContent = t('Offline · check times at the stop');

    if (state.toast) {
      toastEl.hidden = false;
      toastEl.className = `toast${state.toast.kind === 'error' ? ' is-error' : ''}`;
      toastEl.textContent = state.toast.text;
    } else {
      toastEl.hidden = true;
    }

    const selected = store.getSelectedJourney();
    if (!state.selectedTrip && selected?.id !== lastMappedJourneyId) {
      lastMappedJourneyId = selected?.id ?? null;
      map?.setJourney(selected, true);
    }
    map?.setVehicles(state.vehicles);
  }

  function renderAll(state: AppState): void {
    renderChrome(state);
    searchPanel.render(state);
    plannerPanel.render(state);
    boardPanel.render(state);
    savedPanel.render(state);
    settingsModal.render(state);
  }

  store.subscribe(renderAll);
  onLocaleChange(() => renderAll(store.getState()));
  renderAll(store.getState());

  // System listeners & background polling
  window.addEventListener('online', () => store.setOffline(false));
  window.addEventListener('offline', () => store.setOffline(true));
  window.addEventListener('hashchange', handleLocationHash);
  window.matchMedia?.('(prefers-color-scheme: dark)').addEventListener('change', () => {
    if (store.getState().settings.theme === 'system') applyTheme('system', map);
  });

  setInterval(() => {
    if (document.hidden || store.getState().offline) return;
    const selected = store.getSelectedJourney();
    const nowSec = Math.floor(Date.now() / 1000);
    if (
      selected &&
      store.getState().activeTab === 'plan' &&
      selected.dep - 7200 <= nowSec &&
      selected.arr + 1800 >= nowSec
    ) {
      void refreshJourney(selected, true);
    }
  }, REFRESH_INTERVAL_MS);

  setInterval(() => {
    if (!document.hidden && !store.getState().offline) {
      void pollVehicles();
    }
  }, VEHICLES_INTERVAL_MS);

  // Fetch server metadata on startup
  void api.getMeta().then(
    (meta) => store.setMeta(meta),
    () => {},
  );

  handleLocationHash();

  if ('serviceWorker' in navigator && window.location.protocol !== 'file:') {
    void navigator.serviceWorker.register('./sw.js').catch(() => {});
  }
}

if (typeof document !== 'undefined') {
  const root = document.getElementById('app');
  if (root) {
    void bootstrap(root);
  }
}
