// The settings as they are kept on the device: what they are, their defaults, how saved ones are read (store.ts key
// 'app-settings'), and how two tabs of the app share them. The Settings page and the SETTINGS object that the rest of
// the app uses are settings.ts; this part touches no page, so Node runs it (tools/test_settings_store.mts).
//
// Two tabs: each keeps its own copy of the settings and saves all of them at every change. Before a change is saved,
// and whenever another tab saved (the 'storage' event), a tab takes over the settings that were changed in storage
// since it last read or wrote it, one by one; the ones it changed itself stay. So a speed set in one tab and an
// access need set in the other are both kept, instead of the last tab to save writing its old copy over the other's.
import { MAP_LAYERS, type MapGroupKey } from './map-layers.ts';
import { defineKey, jsonKey } from './store.ts';
import { EVENT_PREFERENCES, SETTINGS as SETTINGS_NAME } from './storage-names.ts';

/** A transport type the traveller can switch off in Settings. */
export type TransportMode = 'train' | 'tram' | 'bus' | 'ship' | 'cableway';
/** The settings, as they are saved on the device. */
export interface Settings {
  // Accessibility. The stricter ones include the others: prefs() and journey() give them with that worked out.
  stepFree: boolean;
  fewerStairs: boolean;
  noEscalators: boolean;
  wheelchair: boolean;
  // Walking and changing
  /** Walking speed, one of five: 3, 4, 4.7 (what the timetable assumes), 5.5, 6.5. */
  walkKmh: number;
  /** "Adjust to how I walk": measure the walking pace and move the walking speed to match (walk-pace.ts). */
  autoSpeed: boolean;
  /** Hills: take a flatter way even when it is a few minutes longer… */
  avoidHills: boolean;
  /** …or the quickest way, hills or not (one of the two at most; neither: a flatter way when it is little longer). */
  ignoreHills: boolean;
  /** At a change with time to spare, walk round a hill when there is still a minute in hand. */
  flatterChanges: boolean;
  /** Minutes added to every change, on top of the walk between the two platforms. */
  extraChangeMin: number;
  /** The longest single walk, in minutes. */
  maxWalkMin: number;
  /** "Less outside": of the journeys, the one with the least time in the cold that is little later (src/outside.ts). */
  lessOutside: boolean;
  /** The transport types to travel with; null = all of them. */
  modes: TransportMode[] | null;
  /** Events and places: the groups switched off. */
  mapHidden: MapGroupKey[];
  // Live data
  /** Show the vehicles on the map. */
  liveVehicles: boolean;
  /** A plain opening of the app, with location allowed, shows the departures of the stop nearest to you (main.ts). */
  nearbyOnOpen: boolean;
  /** The tilted map shows train stations in 3D (glass, outside and in) and the walk at its floors' heights; off: the
   *  tilted map draws the route as the flat one does (floor changes as icons), and no stations. */
  stations3dMap: boolean;
  /** The tilted map stands every building up with its real roof (swisstopo's swissBUILDINGS3D, app/buildings.ts). */
  buildings3d: boolean;
  /** The 3D station view offers the first-person walk-through (👁); off: the model, its steps and the play-through only. */
  firstPerson: boolean;
  /** Two fingers twisted on the map turn it (on purpose only: src/pinch-twist.ts); off: two fingers only zoom. */
  twoFingerTurn: boolean;
  /** Replace the top-right menu with the experimental bottom map bar. */
  alternativeSettings: boolean;
  /** While a trip is followed, the phone vibrates once a ride as your stop comes next (src/alight-buzz.ts). */
  alightBuzz: boolean;
  /** The Android app: while you follow a trip, a quiet notification with its next step (trip-reminders.ts). */
  tripNotice: boolean;
  /** A browser: while you follow a trip, the engine sends your stop and the changes by Web Push (app/web-push.ts). Off
   *  until switched on, which asks for the browser's permission. */
  webPush: boolean;
  // Events: show the ones for…
  newcomer: boolean;
  lowVision: boolean;
  freeFood: boolean;
  women: boolean;
  adaptiveSport: boolean;
  /** Show the developer options at the bottom of the Settings page. */
  devOptions: boolean;
  // the fare suggestions: are trips kept (pricing-history.ts)?
  fareTracking: boolean;
  /** Remember what you search for, for "Recent" and "Frequent" in the search (search-history.ts). */
  searchHistory: boolean;
  /** Keep the next hours of departures at your stops and of your saved journeys, for when there is no connection
   *  (src/app/offline-timetables.ts). */
  offlineTimetables: boolean;
}
/** One stop of the walking speed slider (Slow … Fast). */
export interface SpeedPreset {
  label: string;
  kmh: number;
}

export const MODES: TransportMode[] = ['train', 'tram', 'bus', 'ship', 'cableway'];
export const LAYER_KEYS = MAP_LAYERS.GROUPS.map((g) => g.key);
// What the events button shows on a device that has not chosen yet: the rest waits to be switched on
const FIRST_LAYERS: MapGroupKey[] = ['events', 'toilets', 'water'];
export const DEFAULTS: Settings = {
  // Accessibility (stricter ones switch on the ones they include)
  stepFree: false,
  fewerStairs: false,
  noEscalators: false,
  wheelchair: false,
  // Walking and changing
  walkKmh: 4.7,
  autoSpeed: false, // measure how fast you walk and move the walking speed to match (walk-pace.ts); off unless you turn it on
  avoidHills: false,
  ignoreHills: false,
  flatterChanges: true,
  extraChangeMin: 0, // a change takes the walk between the two platforms; minutes here are added to it
  maxWalkMin: 20,
  lessOutside: false,
  modes: null, // null = every transport type
  // Events and places: groups switched off (map-layers.ts GROUPS keys); only FIRST_LAYERS are on at first
  mapHidden: LAYER_KEYS.filter((k) => !FIRST_LAYERS.includes(k)),
  // Live data (live.ts): vehicles on the map; off unless you turn it on (a journey shows its own vehicle either way)
  liveVehicles: false,
  // the departures of the stop nearest to you, as the app opens
  nearbyOnOpen: true,
  // the tilted map: stations in 3D and the walk at its floors' heights
  stations3dMap: true,
  // the tilted map: every building in 3D (loads less with the data saver on)
  buildings3d: true,
  // 3D station view: the first-person walk-through is offered only when switched on
  firstPerson: false,
  // the map: two fingers twisted on purpose turn it
  twoFingerTurn: true,
  alternativeSettings: false,
  // a buzz as your stop comes next, while you follow the trip
  alightBuzz: true,
  tripNotice: true,
  webPush: false,
  // Events
  newcomer: false,
  lowVision: false,
  freeFood: false,
  women: false,
  adaptiveSport: false,
  fareTracking: false,
  searchHistory: true,
  offlineTimetables: true,
  // Developer options (bottom of the page)
  devOptions: false,
};
export const SPEED_PRESETS: SpeedPreset[] = [
  { label: 'Slow', kmh: 3 },
  { label: 'Relaxed', kmh: 4 },
  { label: 'Normal', kmh: 4.7 },
  { label: 'Brisk', kmh: 5.5 },
  { label: 'Fast', kmh: 6.5 },
];
export const STEPPERS = {
  extraChangeMin: { min: 0, max: 15, step: 1 },
  maxWalkMin: { min: 5, max: 60, step: 5 },
};
// Event tags (src/extensions/events/index.ts, swiss-workshops.js) each setting shows
export const EVENT_TAGS = {
  newcomer: ['newcomers', 'language'],
  lowVision: ['blind-low-vision'],
  freeFood: ['free-food'],
  women: ['women'],
  adaptiveSport: ['adaptive-sport'],
};

/** The settings that are a switch, the two with a − and a + button, and the ones that pick events. */
export type FlagKey = { [K in keyof Settings]: Settings[K] extends boolean ? K : never }[keyof Settings];
export type StepperKey = keyof typeof STEPPERS;
export type EventKey = keyof typeof EVENT_TAGS;

export function nearestPreset(kmh: number) {
  let best = 0;
  SPEED_PRESETS.forEach((p, i) => { if (Math.abs(p.kmh - kmh) < Math.abs(SPEED_PRESETS[best].kmh - kmh)) best = i; });
  return best;
}

function clean(saved: Record<string, unknown>) {
  const s = { ...DEFAULTS };
  for (const k in DEFAULTS) if (typeof DEFAULTS[k as keyof Settings] === 'boolean' && typeof saved[k] === 'boolean') s[k as FlagKey] = saved[k];
  if (typeof saved.walkKmh === 'number' && saved.walkKmh > 0) s.walkKmh = SPEED_PRESETS[nearestPreset(saved.walkKmh)].kmh;
  if (s.avoidHills && s.ignoreHills) s.ignoreHills = false;
  for (const k in STEPPERS) {
    const v = saved[k] as number, r = STEPPERS[k as StepperKey];
    if (Number.isInteger(v) && v >= r.min && v <= r.max) s[k as StepperKey] = v;
  }
  if (Array.isArray(saved.mapHidden)) s.mapHidden = LAYER_KEYS.filter((k) => (saved.mapHidden as unknown[]).includes(k));
  if (Array.isArray(saved.modes)) {
    const m = MODES.filter((x) => (saved.modes as unknown[]).includes(x));
    s.modes = m.length && m.length < MODES.length ? m : null;
  }
  return s;
}

/** The event-preference checkboxes from before the settings (an array of event tags); read once, into them. */
const OLD_EVENTS_KEY = jsonKey<unknown[] | null>(EVENT_PREFERENCES, { clean: (v) => (Array.isArray(v) ? v : null), default: () => null });

/** The settings kept; with none, the defaults (and the old event preferences, if those are kept). */
export const SETTINGS_KEY = defineKey<Settings>(SETTINGS_NAME, {
  parse(raw) {
    let saved;
    try { saved = JSON.parse(raw); } catch { return { ...DEFAULTS }; } // unreadable: the defaults, without the old events
    if (!saved || typeof saved !== 'object') return undefined;
    const s = clean(saved);
    // Settings saved when two minutes were added to every change unless the traveller said otherwise (they have no
    // `walkChanges`): those two minutes were the default, not a wish. A change takes the walk now; whoever wants
    // minutes on top sets them again.
    if (!saved.walkChanges && s.extraChangeMin === 2) s.extraChangeMin = 0;
    return s;
  },
  serialize: (s) => JSON.stringify({ ...s, walkChanges: true }),
  default() {
    const s = { ...DEFAULTS };
    // Carry over the old event-preference checkboxes
    const old = OLD_EVENTS_KEY.get();
    if (old) for (const k in EVENT_TAGS) s[k as EventKey] = EVENT_TAGS[k as EventKey].some((t) => old.includes(t));
    return s;
  },
});

const same = (a: unknown, b: unknown) => a === b || JSON.stringify(a) === JSON.stringify(b);

/** A tab's copy of the settings (settings.ts makes the page's one; the tests make one per tab). */
export function settingsCopy() {
  let state = SETTINGS_KEY.get();
  /** What is saved, as this tab last read or wrote it: a setting saved differently now was changed in another tab. */
  let known = state;
  return {
    get: (): Settings => state,
    /**
     * Takes over what another tab changed in storage since this tab last read or wrote it, setting by setting (the
     * ones this tab changed itself and could not save stay). Returns those settings and the copy before, or null when
     * nothing changed.
     */
    pull(): { patch: Partial<Settings>; before: Settings } | null {
      const saved = SETTINGS_KEY.get();
      const patch: Partial<Settings> = {};
      for (const k of Object.keys(DEFAULTS) as (keyof Settings)[]) {
        if (!same(saved[k], known[k]) && !same(saved[k], state[k])) (patch as Record<string, unknown>)[k] = saved[k];
      }
      known = saved;
      if (!Object.keys(patch).length) return null;
      const before = state;
      state = { ...state, ...patch };
      return { patch, before };
    },
    /** Changes settings and saves all of them (call pull() first). Returns the copy before. */
    set(patch: Partial<Settings>): Settings {
      const before = state;
      state = { ...state, ...patch };
      if (SETTINGS_KEY.set(state)) known = state; // (not saved: still applied, for this visit)
      return before;
    },
  };
}
