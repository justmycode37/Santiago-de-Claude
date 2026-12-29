// Single reactive application store with corrupt-JSON-resilient localStorage persistence.
import { DEFAULT_ENGINE_URL, latLonOf, normalizeEngineUrl } from './api.ts';
import {
  Mode,
  PlaceKind,
  type DeparturesResponse,
  type Journey,
  type Meta,
  type Place,
  type Trip,
  type Vehicle,
} from './gen/kante/v1/engine_pb.js';
import { detectLocale, isLocale, type Locale } from './i18n.ts';
import { lineDisplayName } from './format.ts';
import { wantedRidesFromJourney } from './share.ts';

export type ThemeSetting = 'system' | 'light' | 'dark';
export type WalkSpeedSetting = 'slow' | 'normal' | 'fast';
export type ActiveTab = 'plan' | 'board' | 'saved';

export interface PlaceItem {
  id: string;
  name: string;
  detail?: string;
  lat: number;
  lon: number;
  kind: PlaceKind;
  modes?: Mode[];
}

export interface SavedPlace extends PlaceItem {
  label?: string;
  savedAt: number;
}

export interface SavedJourney {
  id: string;
  from: PlaceItem;
  to: PlaceItem;
  via: PlaceItem[];
  dep: number;
  arr: number;
  durationS: number;
  transfers: number;
  lines: string[];
  wanted: string[];
  savedAt: number;
}

export interface AppSettings {
  theme: ThemeSetting;
  lang: Locale;
  walkSpeed: WalkSpeedSetting;
  stepFree: boolean;
  showVehicles: boolean;
  engineUrl: string;
}

export interface RouteOptions {
  modes: Mode[];
  stepFree: boolean;
  arriveBy: boolean;
  timeSec: number | null;
}

export interface ToastMessage {
  id: number;
  text: string;
  kind: 'info' | 'error';
}

export interface AppState {
  activeTab: ActiveTab;
  origin: PlaceItem | null;
  destination: PlaceItem | null;
  via: PlaceItem[];
  options: RouteOptions;
  journeys: Journey[];
  walkOnly: Journey | null;
  earlierCursor: string | null;
  laterCursor: string | null;
  selectedJourneyId: string | null;
  planLoading: boolean;
  planError: string | null;
  planNotices: string[];
  planRealtime: boolean;
  boardStation: PlaceItem | null;
  boardData: DeparturesResponse | null;
  boardLoading: boolean;
  boardError: string | null;
  selectedTrip: Trip | null;
  tripLoading: boolean;
  vehicles: Vehicle[];
  userLocation: { lat: number; lon: number } | null;
  savedPlaces: SavedPlace[];
  savedJourneys: SavedJourney[];
  history: PlaceItem[];
  settings: AppSettings;
  settingsOpen: boolean;
  meta: Meta | null;
  offline: boolean;
  toast: ToastMessage | null;
}

export interface StorageLike {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

export const STORAGE_KEYS = {
  savedPlaces: 'santiago.v2.savedPlaces',
  savedJourneys: 'santiago.v2.savedJourneys',
  history: 'santiago.v2.history',
  settings: 'santiago.v2.settings',
} as const;

const MAX_HISTORY = 20;
const MAX_SAVED_PLACES = 50;
const MAX_SAVED_JOURNEYS = 30;

export function walkSpeedMetersPerSec(speed: WalkSpeedSetting): number {
  switch (speed) {
    case 'slow':
      return 0.9;
    case 'fast':
      return 1.5;
    default:
      return 1.25;
  }
}

export function placeFromProto(place: Place): PlaceItem {
  const pos = latLonOf(place.pos);
  return {
    id: place.id,
    name: place.name || place.detail || `${pos.lat.toFixed(4)}, ${pos.lon.toFixed(4)}`,
    detail: place.detail || undefined,
    lat: pos.lat,
    lon: pos.lon,
    kind: place.kind,
    modes: place.modes.length > 0 ? [...place.modes] : undefined,
  };
}

export function samePlace(a: PlaceItem | null | undefined, b: PlaceItem | null | undefined): boolean {
  if (!a || !b) return false;
  if (a.id && b.id) return a.id === b.id;
  return Math.abs(a.lat - b.lat) < 1e-5 && Math.abs(a.lon - b.lon) < 1e-5 && a.name === b.name;
}

const asObj = (raw: unknown): Record<string, unknown> | null =>
  raw && typeof raw === 'object' && !Array.isArray(raw) ? (raw as Record<string, unknown>) : null;
const finiteNum = (v: unknown, fallback: number): number =>
  typeof v === 'number' && Number.isFinite(v) ? v : fallback;
const strList = (v: unknown): string[] => (Array.isArray(v) ? v.filter((s): s is string => typeof s === 'string') : []);

function sanitizePlace(raw: unknown): PlaceItem | null {
  const obj = asObj(raw);
  if (!obj) return null;
  const name = typeof obj.name === 'string' ? obj.name.trim() : '';
  const lat = finiteNum(obj.lat, NaN);
  const lon = finiteNum(obj.lon, NaN);
  if (!name || Number.isNaN(lat) || Number.isNaN(lon)) return null;
  const modes = Array.isArray(obj.modes) ? (obj.modes.filter((m) => typeof m === 'number') as Mode[]) : [];
  return {
    id: typeof obj.id === 'string' ? obj.id : '',
    name,
    detail: typeof obj.detail === 'string' && obj.detail.trim() ? obj.detail.trim() : undefined,
    lat,
    lon,
    kind: typeof obj.kind === 'number' ? (obj.kind as PlaceKind) : PlaceKind.UNSPECIFIED,
    modes: modes.length > 0 ? modes : undefined,
  };
}

function sanitizeSavedPlace(raw: unknown): SavedPlace | null {
  const base = sanitizePlace(raw);
  const obj = asObj(raw);
  if (!base || !obj) return null;
  return {
    ...base,
    label: typeof obj.label === 'string' && obj.label.trim() ? obj.label.trim() : undefined,
    savedAt: finiteNum(obj.savedAt, Date.now()),
  };
}

function sanitizeSavedJourney(raw: unknown): SavedJourney | null {
  const obj = asObj(raw);
  if (!obj) return null;
  const from = sanitizePlace(obj.from);
  const to = sanitizePlace(obj.to);
  if (!from || !to) return null;
  return {
    id: typeof obj.id === 'string' && obj.id ? obj.id : `${from.id}-${to.id}-${obj.dep ?? 0}`,
    from,
    to,
    via: Array.isArray(obj.via) ? obj.via.map(sanitizePlace).filter((p): p is PlaceItem => p !== null) : [],
    dep: finiteNum(obj.dep, 0),
    arr: finiteNum(obj.arr, 0),
    durationS: finiteNum(obj.durationS, 0),
    transfers: finiteNum(obj.transfers, 0),
    lines: strList(obj.lines),
    wanted: strList(obj.wanted),
    savedAt: finiteNum(obj.savedAt, Date.now()),
  };
}

function defaultSettings(defaultLang: Locale = detectLocale()): AppSettings {
  return {
    theme: 'system',
    lang: defaultLang,
    walkSpeed: 'normal',
    stepFree: false,
    showVehicles: false,
    engineUrl: DEFAULT_ENGINE_URL,
  };
}

function sanitizeSettings(raw: unknown, fallbackLang: Locale): AppSettings {
  const defaults = defaultSettings(fallbackLang);
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return defaults;
  const obj = raw as Record<string, unknown>;
  const theme: ThemeSetting =
    obj.theme === 'light' || obj.theme === 'dark' || obj.theme === 'system' ? obj.theme : defaults.theme;
  const lang: Locale = isLocale(obj.lang) ? obj.lang : defaults.lang;
  const walkSpeed: WalkSpeedSetting =
    obj.walkSpeed === 'slow' || obj.walkSpeed === 'normal' || obj.walkSpeed === 'fast'
      ? obj.walkSpeed
      : defaults.walkSpeed;
  const stepFree = typeof obj.stepFree === 'boolean' ? obj.stepFree : defaults.stepFree;
  const showVehicles = typeof obj.showVehicles === 'boolean' ? obj.showVehicles : defaults.showVehicles;
  const engineUrl =
    typeof obj.engineUrl === 'string' ? (normalizeEngineUrl(obj.engineUrl) ?? defaults.engineUrl) : defaults.engineUrl;
  return { theme, lang, walkSpeed, stepFree, showVehicles, engineUrl };
}

function readJson(storage: StorageLike | null, key: string): unknown {
  if (!storage) return null;
  try {
    const text = storage.getItem(key);
    if (!text) return null;
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function writeJson(storage: StorageLike | null, key: string, value: unknown): void {
  if (!storage) return;
  try {
    storage.setItem(key, JSON.stringify(value));
  } catch {
    // Ignore quota or storage security errors.
  }
}

export function savedJourneyFromJourney(
  journey: Journey,
  from: PlaceItem,
  to: PlaceItem,
  via: readonly PlaceItem[] = [],
  nowMs = Date.now(),
): SavedJourney {
  const lines = journey.legs
    .filter((leg) => leg.kind.case === 'ride')
    .map((leg) => (leg.kind.case === 'ride' ? lineDisplayName(leg.kind.value.line) : ''))
    .filter(Boolean);
  const wanted = wantedRidesFromJourney(journey);
  const key = wanted.length > 0 ? wanted.join(' ') : `${from.id || from.name}|${to.id || to.name}|${journey.dep}`;
  return {
    id: key,
    from,
    to,
    via: [...via],
    dep: journey.dep,
    arr: journey.arr,
    durationS: journey.durationS,
    transfers: journey.transfers,
    lines,
    wanted,
    savedAt: nowMs,
  };
}

export type StoreListener = (state: AppState) => void;

export class AppStore {
  private state: AppState;
  private readonly listeners = new Set<StoreListener>();
  private readonly storage: StorageLike | null;
  // Immutable planned snapshots per journey id so Refresh always sends original HeldRide.dep/arr.
  private readonly plannedJourneys = new Map<string, Journey>();
  private readonly lastRefreshedAt = new Map<string, number>();
  private toastSeq = 0;

  constructor(storage?: StorageLike | null, defaultLang: Locale = detectLocale()) {
    this.storage = storage === undefined ? (typeof localStorage !== 'undefined' ? localStorage : null) : storage;

    const rawPlaces = readJson(this.storage, STORAGE_KEYS.savedPlaces);
    const savedPlaces = Array.isArray(rawPlaces)
      ? rawPlaces
          .map(sanitizeSavedPlace)
          .filter((p): p is SavedPlace => p !== null)
          .slice(0, MAX_SAVED_PLACES)
      : [];

    const rawJourneys = readJson(this.storage, STORAGE_KEYS.savedJourneys);
    const savedJourneys = Array.isArray(rawJourneys)
      ? rawJourneys
          .map(sanitizeSavedJourney)
          .filter((j): j is SavedJourney => j !== null)
          .slice(0, MAX_SAVED_JOURNEYS)
      : [];

    const rawHistory = readJson(this.storage, STORAGE_KEYS.history);
    const history = Array.isArray(rawHistory)
      ? rawHistory
          .map(sanitizePlace)
          .filter((p): p is PlaceItem => p !== null)
          .slice(0, MAX_HISTORY)
      : [];

    const settings = sanitizeSettings(readJson(this.storage, STORAGE_KEYS.settings), defaultLang);

    this.state = {
      activeTab: 'plan',
      origin: null,
      destination: null,
      via: [],
      options: {
        modes: [],
        stepFree: settings.stepFree,
        arriveBy: false,
        timeSec: null,
      },
      journeys: [],
      walkOnly: null,
      earlierCursor: null,
      laterCursor: null,
      selectedJourneyId: null,
      planLoading: false,
      planError: null,
      planNotices: [],
      planRealtime: false,
      boardStation: null,
      boardData: null,
      boardLoading: false,
      boardError: null,
      selectedTrip: null,
      tripLoading: false,
      vehicles: [],
      userLocation: null,
      savedPlaces,
      savedJourneys,
      history,
      settings,
      settingsOpen: false,
      meta: null,
      offline: typeof navigator !== 'undefined' ? !navigator.onLine : false,
      toast: null,
    };
  }

  getState(): AppState {
    return this.state;
  }

  subscribe(listener: StoreListener): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  private update(patch: Partial<AppState>): void {
    this.state = { ...this.state, ...patch };
    for (const listener of this.listeners) {
      listener(this.state);
    }
  }

  setActiveTab(activeTab: ActiveTab): void {
    if (this.state.activeTab === activeTab) return;
    this.update({ activeTab });
  }

  private emptyPlanPatch(): Partial<AppState> {
    this.plannedJourneys.clear();
    this.lastRefreshedAt.clear();
    return {
      journeys: [],
      walkOnly: null,
      earlierCursor: null,
      laterCursor: null,
      selectedJourneyId: null,
      planNotices: [],
      planLoading: false,
      planError: null,
    };
  }

  clearRoute(): void {
    this.update({ origin: null, destination: null, via: [], ...this.emptyPlanPatch() });
  }

  setOrigin(place: PlaceItem | null): void {
    this.update(place ? { origin: place, planError: null } : { origin: null, ...this.emptyPlanPatch() });
    if (place) this.recordHistory(place);
  }

  setDestination(place: PlaceItem | null): void {
    this.update(place ? { destination: place, planError: null } : { destination: null, ...this.emptyPlanPatch() });
    if (place) this.recordHistory(place);
  }

  swapEndpoints(): void {
    this.update({
      origin: this.state.destination,
      destination: this.state.origin,
      via: [...this.state.via].reverse(),
      planError: null,
    });
  }

  addVia(place: PlaceItem): void {
    if (this.state.via.length >= 3) return;
    this.update({ via: [...this.state.via, place], planError: null });
    this.recordHistory(place);
  }

  setViaAt(index: number, place: PlaceItem): void {
    if (index < 0 || index >= this.state.via.length) return;
    const next = [...this.state.via];
    next[index] = place;
    this.update({ via: next, planError: null });
    this.recordHistory(place);
  }

  removeVia(index: number): void {
    if (index < 0 || index >= this.state.via.length) return;
    const next = this.state.via.filter((_, i) => i !== index);
    this.update({ via: next, planError: null });
  }

  setRouteOptions(patch: Partial<RouteOptions>): void {
    this.update({ options: { ...this.state.options, ...patch } });
  }

  toggleMode(mode: Mode): void {
    const current = this.state.options.modes;
    const exists = current.includes(mode);
    const next = exists ? current.filter((m) => m !== mode) : [...current, mode];
    this.setRouteOptions({ modes: next });
  }

  setPlanLoading(planLoading: boolean): void {
    this.update({ planLoading, planError: planLoading ? null : this.state.planError });
  }

  setPlanResult(result: {
    journeys: Journey[];
    walkOnly: Journey | null;
    earlier: string | null;
    later: string | null;
    realtime: boolean;
    notices?: string[];
    selectId?: string | null;
    appendMode?: 'replace' | 'earlier' | 'later';
  }): void {
    const mode = result.appendMode ?? 'replace';
    let journeys: Journey[];
    if (mode === 'earlier') {
      const seen = new Set(this.state.journeys.map((j) => j.id));
      journeys = [...result.journeys.filter((j) => !seen.has(j.id)), ...this.state.journeys];
    } else if (mode === 'later') {
      const seen = new Set(this.state.journeys.map((j) => j.id));
      journeys = [...this.state.journeys, ...result.journeys.filter((j) => !seen.has(j.id))];
    } else {
      journeys = result.journeys;
    }

    const selectedJourneyId =
      result.selectId !== undefined
        ? result.selectId
        : mode === 'replace'
          ? (journeys[0]?.id ?? result.walkOnly?.id ?? null)
          : this.state.selectedJourneyId;

    if (mode === 'replace') {
      this.plannedJourneys.clear();
      this.lastRefreshedAt.clear();
    }
    for (const j of result.journeys) {
      if (!this.plannedJourneys.has(j.id)) this.plannedJourneys.set(j.id, j);
    }
    if (result.walkOnly && !this.plannedJourneys.has(result.walkOnly.id)) {
      this.plannedJourneys.set(result.walkOnly.id, result.walkOnly);
    }

    this.update({
      journeys,
      walkOnly: result.walkOnly ?? (mode === 'replace' ? null : this.state.walkOnly),
      earlierCursor: mode === 'later' ? this.state.earlierCursor : result.earlier,
      laterCursor: mode === 'earlier' ? this.state.laterCursor : result.later,
      selectedJourneyId,
      planRealtime: result.realtime,
      planNotices: result.notices ?? [],
      planLoading: false,
      planError: null,
    });
  }

  setPlanError(planError: string | null): void {
    this.update(planError ? { ...this.emptyPlanPatch(), planError } : { planError: null, planLoading: false });
  }

  selectJourney(id: string | null): void {
    this.update({ selectedJourneyId: id, selectedTrip: null });
  }

  getSelectedJourney(): Journey | null {
    const id = this.state.selectedJourneyId;
    if (!id) return null;
    if (this.state.walkOnly && this.state.walkOnly.id === id) return this.state.walkOnly;
    return this.state.journeys.find((j) => j.id === id) ?? null;
  }

  getPlannedJourney(journey: Journey): Journey {
    const existing = this.plannedJourneys.get(journey.id);
    if (existing) return existing;
    this.plannedJourneys.set(journey.id, journey);
    return journey;
  }

  getLastRefreshedAt(journeyId: string): number | undefined {
    return this.lastRefreshedAt.get(journeyId);
  }

  applyJourneyRefresh(
    journeyId: string,
    trips: readonly Trip[],
    said: Journey['said'] | undefined,
    realtime: boolean,
    refreshedAtSec = Math.floor(Date.now() / 1000),
  ): Journey | null {
    const existing =
      this.state.journeys.find((j) => j.id === journeyId) ??
      (this.state.walkOnly?.id === journeyId ? this.state.walkOnly : null);
    if (!existing) return null;

    const tripByKey = new Map<string, Trip>();
    for (const trip of trips) {
      tripByKey.set(`${trip.tripId}|${trip.serviceDate}`, trip);
    }

    const updatedLegs = existing.legs.map((leg) => {
      if (leg.kind.case !== 'ride') return leg;
      const ride = leg.kind.value;
      const trip = tripByKey.get(`${ride.tripId}|${ride.serviceDate}`);
      if (!trip) return leg;
      const callBySeq = new Map(trip.calls.map((c) => [c.seq, c]));
      const from = ride.from ? (callBySeq.get(ride.from.seq) ?? ride.from) : ride.from;
      const to = ride.to ? (callBySeq.get(ride.to.seq) ?? ride.to) : ride.to;
      const intermediate = ride.intermediate.map((c) => callBySeq.get(c.seq) ?? c);
      return {
        ...leg,
        kind: {
          case: 'ride' as const,
          value: {
            ...ride,
            from,
            to,
            intermediate,
            cancelled: trip.cancelled,
            live: trip.live,
          },
        },
      };
    });

    const dep = said && said.leave > 0 ? said.leave : existing.dep;
    const arr = said && said.arrive > 0 ? said.arrive : existing.arr;
    const durationS =
      said && said.leave > 0 && said.arrive >= said.leave ? said.arrive - said.leave : existing.durationS;
    const updated: Journey = {
      ...existing,
      legs: updatedLegs,
      said: said ?? existing.said,
      dep,
      arr,
      durationS,
    };

    if (realtime || trips.length > 0 || said) {
      this.lastRefreshedAt.set(journeyId, refreshedAtSec);
    }

    const journeys = this.state.journeys.map((j) => (j.id === journeyId ? updated : j));
    const walkOnly = this.state.walkOnly?.id === journeyId ? updated : this.state.walkOnly;
    this.update({
      journeys,
      walkOnly,
      planRealtime: realtime || this.state.planRealtime,
    });
    return updated;
  }

  setBoardStation(station: PlaceItem | null): void {
    this.update({ boardStation: station, boardData: null, boardError: null, selectedTrip: null });
    if (station) this.recordHistory(station);
  }

  setBoardLoading(boardLoading: boolean): void {
    this.update({ boardLoading, boardError: boardLoading ? null : this.state.boardError });
  }

  setBoardData(boardData: DeparturesResponse): void {
    this.update({ boardData, boardLoading: false, boardError: null });
  }

  setBoardError(boardError: string | null): void {
    this.update({ boardError, boardLoading: false });
  }

  setTripLoading(tripLoading: boolean): void {
    this.update({ tripLoading });
  }

  setSelectedTrip(selectedTrip: Trip | null): void {
    this.update({ selectedTrip, tripLoading: false });
  }

  setVehicles(vehicles: Vehicle[]): void {
    if (vehicles.length === 0 && this.state.vehicles.length === 0) return;
    this.update({ vehicles });
  }

  setUserLocation(userLocation: { lat: number; lon: number } | null): void {
    this.update({ userLocation });
  }

  setMeta(meta: Meta | null): void {
    this.update({ meta });
  }

  setOffline(offline: boolean): void {
    if (this.state.offline === offline) return;
    this.update({ offline });
  }

  setSettingsOpen(settingsOpen: boolean): void {
    if (this.state.settingsOpen === settingsOpen) return;
    this.update({ settingsOpen });
  }

  showToast(text: string, kind: 'info' | 'error' = 'info'): number {
    const id = ++this.toastSeq;
    this.update({ toast: { id, text, kind } });
    return id;
  }

  clearToast(id?: number): void {
    if (!this.state.toast) return;
    if (id !== undefined && this.state.toast.id !== id) return;
    this.update({ toast: null });
  }

  recordHistory(place: PlaceItem): void {
    if (!place.id && !place.name.trim()) return;
    const filtered = this.state.history.filter((p) => !samePlace(p, place));
    const history = [place, ...filtered].slice(0, MAX_HISTORY);
    writeJson(this.storage, STORAGE_KEYS.history, history);
    this.update({ history });
  }

  clearHistory(): void {
    writeJson(this.storage, STORAGE_KEYS.history, []);
    this.update({ history: [] });
  }

  savePlace(place: PlaceItem, label?: string): void {
    const entry: SavedPlace = { ...place, label: label || undefined, savedAt: Date.now() };
    const filtered = this.state.savedPlaces.filter((p) => {
      if (label && p.label === label) return false;
      return !samePlace(p, place);
    });
    const savedPlaces = [entry, ...filtered].slice(0, MAX_SAVED_PLACES);
    writeJson(this.storage, STORAGE_KEYS.savedPlaces, savedPlaces);
    this.update({ savedPlaces });
  }

  removeSavedPlace(place: PlaceItem): void {
    const savedPlaces = this.state.savedPlaces.filter((p) => !samePlace(p, place));
    writeJson(this.storage, STORAGE_KEYS.savedPlaces, savedPlaces);
    this.update({ savedPlaces });
  }

  isPlaceSaved(place: PlaceItem | null): boolean {
    if (!place) return false;
    return this.state.savedPlaces.some((p) => samePlace(p, place));
  }

  saveJourney(entry: SavedJourney): void {
    const filtered = this.state.savedJourneys.filter((j) => j.id !== entry.id);
    const savedJourneys = [entry, ...filtered].slice(0, MAX_SAVED_JOURNEYS);
    writeJson(this.storage, STORAGE_KEYS.savedJourneys, savedJourneys);
    this.update({ savedJourneys });
  }

  removeSavedJourney(id: string): void {
    const savedJourneys = this.state.savedJourneys.filter((j) => j.id !== id);
    writeJson(this.storage, STORAGE_KEYS.savedJourneys, savedJourneys);
    this.update({ savedJourneys });
  }

  isJourneySaved(journey: Journey | null): boolean {
    if (!journey) return false;
    const wanted = wantedRidesFromJourney(journey).join(' ');
    if (!wanted) return false;
    return this.state.savedJourneys.some((j) => j.id === wanted);
  }

  updateSettings(patch: Partial<AppSettings>): void {
    const next: AppSettings = { ...this.state.settings, ...patch };
    writeJson(this.storage, STORAGE_KEYS.settings, next);
    const nextOptions =
      patch.stepFree !== undefined ? { ...this.state.options, stepFree: patch.stepFree } : this.state.options;
    this.update({ settings: next, options: nextOptions });
  }

  resetSettings(): void {
    const next = defaultSettings();
    writeJson(this.storage, STORAGE_KEYS.settings, next);
    this.update({
      settings: next,
      options: { ...this.state.options, stepFree: next.stepFree },
    });
  }
}
