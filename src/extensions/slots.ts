import type { JourneyStep } from '../app/journey-steps.ts';
import type { SearchCategory } from '../app/categories.ts';
import type { MapGroupKey } from '../map-layers.ts';
import type { Theme } from '../theme.ts';
import type { TicketFare } from '../pricing-history.ts';
import type { Fix } from '../gps-filter.ts';
import type { Journey, JourneyOptions } from '../engine-journey.ts';
import type { JourneyDest, JourneyOrigin } from '../app/state.ts';
import type { JourneyQuery } from '../app/time-picker.ts';

export interface PlatformViewArgs {
  uic: string;
  edge: { ll: LngLat; ref: string; level: number | null };
  whole: boolean;
}
export interface JourneyPlanned { req: number; steps: JourneyStep[] }
export interface FareTrip { from: string; to: string; departure: string | null; rides: (string | null)[][] }
export interface FareRowArgs { trip: FareTrip; hasTicket: boolean; quote: Promise<TicketFare | null> }
export interface JourneyTrip { origin: JourneyOrigin; dest: JourneyDest; query: JourneyQuery; options: JourneyOptions }
export interface JourneyEnd { conn: Journey; at: 'start' | 'end'; time: number }
export interface FareRow { row: HTMLElement; form?: HTMLElement; refresh?: () => void }
export interface MapOverlay {
  id: string;
  label: string;
  groups: MapGroupKey[];
  sources?: () => Record<string, maplibregl.SourceSpecification>;
  layers?: (theme: Theme) => maplibregl.LayerSpecification[];
  tapLayers?: string[];
  onTap?: (feature: maplibregl.MapGeoJSONFeature) => void;
  update: () => void;
}
export interface PlaceActionArgs { title: string; lngLat: LngLat; where: 'popup' | 'card' }
export interface MapPressItem { label: string; pin: 'from' | 'to'; run: () => void }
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
  'position': (fix: Fix) => void;
  'map.overlays': MapOverlay;
  'place.actions': (args: PlaceActionArgs) => HTMLElement | null;
  'map.press': (lngLat: LngLat) => MapPressItem[] | null;
  'search.categories': SearchCategory;
  'settings.parts': SettingsPart;
}
export type SlotName = keyof SlotMap;
export type EventSlot = 'journey.planned' | 'position';

const items = new Map<SlotName, unknown[]>();
const last = new Map<EventSlot, unknown>();
const isEvent = (slot: SlotName): slot is EventSlot => slot === 'journey.planned' || slot === 'position';
const listeners = new Map<SlotName, Set<() => void>>();
let version = 0;

function changed(slot: SlotName) {
  version++;
  for (const fn of [...(listeners.get(slot) || [])]) try { fn(); } catch (e) { console.error(e); }
}

export const SLOTS = {
  add<K extends SlotName>(slot: K, item: SlotMap[K]): () => void {
    let list = items.get(slot);
    if (!list) items.set(slot, (list = []));
    list.push(item);
    changed(slot);
    if (isEvent(slot) && last.has(slot)) {
      try { (item as (value: unknown) => void)(last.get(slot)); } catch (e) { console.error(e); }
    }
    let gone = false;
    return () => {
      if (gone) return;
      gone = true;
      const i = list.indexOf(item);
      if (i >= 0) list.splice(i, 1);
      changed(slot);
    };
  },
  list<K extends SlotName>(slot: K): SlotMap[K][] {
    return [...(items.get(slot) || [])] as SlotMap[K][];
  },
  onChange(slot: SlotName | SlotName[], fn: () => void): () => void {
    const names = Array.isArray(slot) ? slot : [slot];
    for (const n of names) {
      if (!listeners.has(n)) listeners.set(n, new Set());
      listeners.get(n)!.add(fn);
    }
    return () => { for (const n of names) listeners.get(n)?.delete(fn); };
  },
  forget(slot: EventSlot): void { last.delete(slot); },
  emit<K extends EventSlot>(slot: K, value: Parameters<SlotMap[K]>[0]): void {
    last.set(slot, value);
    SLOTS.render(slot, (fn) => (fn as (v: typeof value) => void)(value));
  },
  get version(): number { return version; },
  render<K extends SlotName, R>(slot: K, call: (item: SlotMap[K]) => R | null | undefined): R[] {
    const out: R[] = [];
    for (const item of SLOTS.list(slot)) {
      try { const r = call(item); if (r != null) out.push(r); } catch (e) { console.error(e); }
    }
    return out;
  },
};
