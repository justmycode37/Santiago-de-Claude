// The extension points: the places in the app where an add-on (src/extensions/) puts what it brings. Core owns each
// one and draws whatever is in it; an add-on adds an item while it is on and the item goes when it is switched off
// (ExtensionContext.contribute, host.ts). Nothing here touches the page, so the tests import it as it is.
//
// A new extension point is one more line in SlotMap below, and the part of the page that owns it reading
// SLOTS.list(name) where it draws (and SLOTS.onChange(name) to draw again when an add-on comes or goes).
import type { JourneyStep } from '../app/journey-steps.ts';
import type { SearchCategory } from '../app/categories.ts';
import type { MapGroupKey } from '../map-layers.ts';
import type { Theme } from '../theme.ts';
import type { TicketFare } from '../pricing-history.ts';

/** A platform or stop as its popup on the map shows it (platforms.ts). */
export interface PlatformViewArgs {
  /** The stop's UIC number. */
  uic: string;
  /** The edge shown (or the stop's middle, ref ''). */
  edge: { ll: LngLat; ref: string; level: number | null };
}
/** A GPS fix, as location.ts hands it on. */
export interface PositionFix { ll: LngLat; accuracy: number; heading?: number; at: number }
/** A journey whose walks are being worked out (routing.ts refineJourney): `req` is journey.req at the time. */
export interface JourneyPlanned { req: number; steps: JourneyStep[] }
/** The trip as the fare row prices it (app/fare-quote.ts). */
export interface FareTrip { from: string; to: string; departure: string | null; rides: (string | null)[][] }
/** What the journey's fare row gets: the trip, whether there is a ticket link, and the fare service's quote. */
export interface FareRowArgs { trip: FareTrip; hasTicket: boolean; quote: Promise<TicketFare | null> }
/** A fare row in place of core's (the fares add-on): `form` goes below the action bar, `row` beside or above it. */
export interface FareRow { row: HTMLElement; form?: HTMLElement; refresh?: () => void }

/**
 * Something drawn on the map that the ••• menu's button shows and hides (app/overlays.ts), e.g. the events' cards or
 * the places' icons. Its style parts are put into every style the map gets (theme, satellite); `update()` is called
 * whenever what should show may have changed (the button, Settings, a journey starting or ending, a category).
 */
export interface MapOverlay {
  id: string;
  /** For the menu button's name: "Events", "Places". */
  label: string;
  /** The groups of Settings › "Events and places" it draws (map-layers.ts GROUPS keys). */
  groups: MapGroupKey[];
  /** Sources and layers for the map's style (above the base map's, below the platforms and the route). */
  sources?: () => Record<string, maplibregl.SourceSpecification>;
  layers?: (theme: Theme) => maplibregl.LayerSpecification[];
  /** Layers a tap on the map picks from (within ~16 px, with the platform dots), and what a tap on one does. */
  tapLayers?: string[];
  onTap?: (feature: maplibregl.MapGeoJSONFeature) => void;
  update: () => void;
}
/** A part of the Settings page: `where` names its place (a slot in index.html, data-ext-slot="settings.<where>"). */
export interface SettingsPart {
  /** tickets: rows in "Tickets and travelcards"; map: rows in "Map and display"; sections: whole sections before
   *  "Reset all settings"; dev: in the developer options. */
  where: 'tickets' | 'map' | 'sections' | 'dev';
  element: HTMLElement;
  /** Called whenever the page draws its switches again (a change, opening it). */
  render?: () => void;
}

export interface SlotMap {
  /** Buttons for a walk or a change in the journey's steps ("3D view"). */
  'journey.stepViews': (step: JourneyStep, index: number) => HTMLElement | null;
  /** Buttons in the journey's action bar, after Start ("AR"). */
  'journey.actions': () => HTMLElement | null;
  /** The fare row of the journey's footer, in place of core's quote (the first that answers counts). */
  'journey.fare': (args: FareRowArgs) => FareRow | null;
  /** Called when a journey's walks are being worked out. */
  'journey.planned': (info: JourneyPlanned) => void;
  /** Buttons in a platform's popup on the map ("3D view"). */
  'platform.views': (args: PlatformViewArgs) => HTMLElement | null;
  /** Called with every GPS fix. */
  'position': (fix: PositionFix) => void;
  'map.overlays': MapOverlay;
  /** More chips for the empty search ("Language courses"). */
  'search.categories': SearchCategory;
  'settings.parts': SettingsPart;
}
export type SlotName = keyof SlotMap;

const items = new Map<SlotName, unknown[]>();
const listeners = new Map<SlotName, Set<() => void>>();
let version = 0;

function changed(slot: SlotName) {
  version++;
  for (const fn of [...(listeners.get(slot) || [])]) {
    try { fn(); } catch (e) { console.error(e); }
  }
}

export const SLOTS = {
  /** Puts an item into an extension point; returns the function that takes it out again. */
  add<K extends SlotName>(slot: K, item: SlotMap[K]): () => void {
    let list = items.get(slot);
    if (!list) items.set(slot, (list = []));
    list.push(item);
    changed(slot);
    let gone = false;
    return () => {
      if (gone) return;
      gone = true;
      const i = list.indexOf(item);
      if (i >= 0) list.splice(i, 1);
      changed(slot);
    };
  },
  /** What is in an extension point now, in the order it was added (a copy). */
  list<K extends SlotName>(slot: K): SlotMap[K][] {
    return [...(items.get(slot) || [])] as SlotMap[K][];
  },
  /** `fn` is called after an item comes into or leaves one of these extension points. Returns its remover. */
  onChange(slot: SlotName | SlotName[], fn: () => void): () => void {
    const names = Array.isArray(slot) ? slot : [slot];
    for (const n of names) {
      if (!listeners.has(n)) listeners.set(n, new Set());
      listeners.get(n)!.add(fn);
    }
    return () => { for (const n of names) listeners.get(n)?.delete(fn); };
  },
  /** Goes up by one at every change of any extension point (a cheap "has anything changed since"). */
  get version(): number { return version; },
  /** Calls each function in an extension point with `args` and keeps what they return (null dropped). A function
   *  that throws is left out, so one add-on cannot break the part of the page that draws it. */
  render<K extends SlotName, R>(slot: K, call: (item: SlotMap[K]) => R | null | undefined): R[] {
    const out: R[] = [];
    for (const item of SLOTS.list(slot)) {
      try {
        const r = call(item);
        if (r != null) out.push(r);
      } catch (e) { console.error(e); }
    }
    return out;
  },
};
