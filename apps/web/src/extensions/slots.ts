import type { JourneyStep } from '../app/journey-steps.ts';
import type { SearchCategory } from '../app/categories.ts';
import type { MapGroupKey } from '../map-layers.ts';
import type { Theme } from '../theme.ts';
import type { TicketFare } from '../pricing-history.ts';
import type { Fix } from '../gps-filter.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import type { JourneyDest, JourneyOrigin } from '../app/state.ts';
import type { JourneyQuery } from '../app/trip-ends.ts';
export interface PlatformViewArgs {
  uic: string;
  edge: { ll: LngLat; ref: string; level: number | null };
  whole: boolean;
}
export interface JourneyPlanned {
  req: number;
  steps: JourneyStep[];
}
export interface FareTrip {
  from: string;
  to: string;
  departure: string | null;
  rides: (string | null)[][];
}
export interface FareRowArgs {
  trip: FareTrip;
  hasTicket: boolean;
  quote: Promise<TicketFare | null>;
}
export interface JourneyTrip {
  origin: JourneyOrigin;
  dest: JourneyDest;
  query: JourneyQuery;
  options: JourneyOptions;
}
export interface JourneyEnd {
  conn: Journey;
  at: 'start' | 'end';
  time: number;
}
export interface FareRow {
  row: HTMLElement;
  form?: HTMLElement;
  refresh?: () => void;
}
export interface MapOverlay {
  id: string;
  label: string;
  groups: MapGroupKey[];
  tapLayers?: string[];
  update: () => void;
  sources?: () => Record<string, maplibregl.SourceSpecification>;
  layers?: (theme: Theme) => maplibregl.LayerSpecification[];
  onTap?: (feature: maplibregl.MapGeoJSONFeature) => void;
}
export interface PlaceActionArgs {
  title: string;
  lngLat: LngLat;
  where: 'popup' | 'card';
}
export interface MapPressItem {
  label: string;
  pin: 'from' | 'to';
  run: () => void;
}
export interface SettingsPart {
  where: 'tickets' | 'map' | 'sections' | 'dev' | 'ski' | 'ski-track' | 'mtb-track';
  element: HTMLElement;
  render?: () => void;
}
export interface SlotMap {
  'journey.stepViews': (step: JourneyStep, index: number) => HTMLElement | null;
  'journey.actions': () => HTMLElement | null;
  'journey.fare': (args: FareRowArgs) => FareRow | null;
  'journey.optionRows': (trip: JourneyTrip) => HTMLElement | null;
  'journey.ends': (end: JourneyEnd) => HTMLElement[] | null;
  'journey.span': (conn: Journey) => { start?: number; end?: number } | null;
  'journey.changed': () => void;
  'journey.planned': (info: JourneyPlanned) => void;
  'journey.started': (dest: JourneyDest) => void;
  'journey.ended': () => void;
  'platform.views': (args: PlatformViewArgs) => HTMLElement | null;
  position: (fix: Fix) => void;
  'map.overlays': MapOverlay;
  'place.actions': (args: PlaceActionArgs) => HTMLElement | null;
  'map.press': (lngLat: LngLat) => MapPressItem[] | null;
  'search.categories': SearchCategory;
  'settings.parts': SettingsPart;
}
export type SlotName = keyof SlotMap;
export type EventSlot = 'journey.planned' | 'position';
const items = new Map<SlotName, unknown[]>(),
  last = new Map<EventSlot, unknown>(),
  listeners = new Map<SlotName, Set<() => void>>();
const isEvent = (slot: SlotName): slot is EventSlot => slot === 'journey.planned' || slot === 'position';
const bucket = <K, V>(m: Map<K, V>, k: K, init: () => V) => m.get(k) ?? m.set(k, init()).get(k)!;
const run = <T>(fn: () => T): T | undefined => {
  try {
    return fn();
  } catch (e) {
    console.error(e);
  }
};
let version = 0;
function changed(slot: SlotName) {
  version++;
  for (const fn of [...(listeners.get(slot) || [])]) run(fn);
}
export const SLOTS = {
  add<K extends SlotName>(slot: K, item: SlotMap[K]): () => void {
    const list = bucket(items, slot, () => []);
    list.push(item);
    changed(slot);
    if (isEvent(slot) && last.has(slot)) run(() => (item as (v: unknown) => void)(last.get(slot)));
    let gone = false;
    return () => {
      if (gone) return;
      gone = true;
      const i = list.indexOf(item);
      if (i >= 0) list.splice(i, 1);
      changed(slot);
    };
  },
  list: <K extends SlotName>(slot: K): SlotMap[K][] => [...(items.get(slot) || [])] as SlotMap[K][],
  onChange(slot: SlotName | SlotName[], fn: () => void): () => void {
    const names = Array.isArray(slot) ? slot : [slot];
    for (const n of names) bucket(listeners, n, () => new Set()).add(fn);
    return () => {
      for (const n of names) listeners.get(n)?.delete(fn);
    };
  },
  forget: (slot: EventSlot): void => void last.delete(slot),
  emit<K extends EventSlot>(slot: K, value: Parameters<SlotMap[K]>[0]): void {
    last.set(slot, value);
    SLOTS.render(slot, (fn) => (fn as (v: typeof value) => void)(value));
  },
  get version(): number {
    return version;
  },
  render: <K extends SlotName, R>(slot: K, call: (item: SlotMap[K]) => R | null | undefined): R[] =>
    SLOTS.list(slot)
      .map((item) => run(() => call(item)))
      .filter((r): r is R => r != null),
};
