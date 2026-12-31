// Action & map seam connecting the fast shell (frame/now/menu/strip) to the deferred full app & the map.
import type { Journey } from '../engine-journey.ts';
import type { BoardDeparture } from '../engine-departures.ts';
import type { SharedJourney } from '../shared-journey.ts';
import type { HistoryPlace } from '../search-history.ts';
import type { JourneyDest, JourneyOrigin } from './state.ts';
import type { SearchField, SearchResult } from './search.ts';
import type { JourneyQuery } from './trip-ends.ts';
import type { MapView } from './overlays.ts';
import type { MapEngine } from '../map-engine/map-engine.ts';
import { LAYERS } from '../layers.ts';
import { flagKey } from '../store.ts';

export interface AppActions {
  showDestinationJourney(
    r: JourneyDest,
    quiet?: boolean,
    shared?: SharedJourney,
    again?: { query: JourneyQuery; origin?: JourneyOrigin; restore?: boolean },
  ): boolean;
  startHere(): boolean;
  setRole(role: 'home' | 'work'): void;
  openSaved(j: SharedJourney): void;
  openBoardById(id: string): Promise<boolean>;
  followDeparture(d: BoardDeparture): void;
  openPlaceResult(r: SearchResult): void;
  openField(f: SearchField, at?: number): void;
  uncoverSearch(): void;
  closeBoard(): void;
  queueSheet(): void;
  showWay(j: Journey): void;
  hideWay(): void;
  setMapView(v: MapView): Promise<void>;
  getMapView(): MapView;
  in3D(): boolean;
  set3D(on: boolean): void;
  on3D(fn: () => void): void;
  /** On the map, with its levels to choose from (`key`: data/stations3d/places.json). */
  showStation(key: string): void;
  isAddonOn(id: string): boolean;
  /** Starts the add-ons that are on, if they have not been: before that none counts as on. */
  addonsStarted(): Promise<void>;
}

const FLAT_KEY = flagKey('look-flat');
let mapInstance: MapEngine | null = null;
const mapWaiters: ((m: MapEngine) => void)[] = [];
const appWaiters: ((a: AppActions) => void)[] = [];
/** What the visit was opened for (src/main.ts): the app takes a link out of the address as it starts. */
export const visit = { asked: false };
let appLoader: (() => Promise<void>) | null = null;
let appActions: AppActions | null = null;

export const setAppLoader = (fn: () => Promise<void>) => {
  appLoader = fn;
};
export const ensureApp = (): Promise<void> =>
  appActions ? Promise.resolve() : appLoader ? appLoader() : Promise.resolve();
export const isAppReady = () => !!appActions;

export function registerMap(m: MapEngine) {
  if (mapInstance) return;
  mapInstance = m;
  mapWaiters.splice(0).forEach((fn) => fn(m));
}
export const getMap = (): MapEngine | null => mapInstance;
export const whenMap = (fn: (m: MapEngine) => void) => (mapInstance ? fn(mapInstance) : void mapWaiters.push(fn));

export function registerAppActions(actions: AppActions) {
  appActions = actions;
  appWaiters.splice(0).forEach((fn) => fn(actions));
}

export const getAppActions = () => appActions;
/** Once the app has come, without asking for it. */
export const whenApp = (fn: (a: AppActions) => void) => (appActions ? fn(appActions) : void appWaiters.push(fn));

/** Whether the page is still the one of now, with nothing else opened on it: what was tapped before the app had come is dropped otherwise. */
export function stillHere(): () => boolean {
  const { dataset } = document.documentElement,
    page = dataset.page,
    top = LAYERS.top();
  return () => dataset.page === page && [null, 'page', top].includes(LAYERS.top());
}

/** Run an action synchronously if the full app is ready, otherwise load the full app and run it, if the user has not moved on. */
export function runApp(fn: (a: AppActions) => void) {
  if (appActions) return fn(appActions);
  const here = stillHere();
  void ensureApp().then(() => {
    if (appActions && here()) fn(appActions);
  });
}

export function getMapView(): MapView {
  if (appActions) return appActions.getMapView();
  try {
    return localStorage.getItem('mapView') === 'satellite' ? 'satellite' : 'map';
  } catch {
    return 'map';
  }
}

export function setMapView(v: MapView): Promise<void> {
  return appActions ? appActions.setMapView(v) : ensureApp().then(() => appActions?.setMapView(v));
}

export function in3D(): boolean {
  return appActions ? appActions.in3D() : !FLAT_KEY.get();
}

export function set3D(on: boolean): void {
  if (appActions) appActions.set3D(on);
  else {
    FLAT_KEY.set(!on);
    void ensureApp().then(() => appActions?.set3D(on));
  }
}

export const on3D = (fn: () => void): void => whenApp((a) => a.on3D(fn));

export function showOnMapPlace(p: HistoryPlace, onPhone: () => void) {
  if (appActions) appActions.hideWay();
  onPhone();
  runApp((a) =>
    a.openPlaceResult({
      title: p.title,
      subtitle: p.sub,
      kind: p.kind,
      origin: p.origin,
      lngLat: p.ll,
      ...(p.kanteId && { kanteId: p.kanteId }),
    } as SearchResult),
  );
}
