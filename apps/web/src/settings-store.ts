import { MAP_LAYERS, type MapGroupKey } from './map-layers.ts';
import { defineKey, jsonKey } from './store.ts';
import { EVENT_PREFERENCES, SETTINGS as SETTINGS_NAME } from './storage-names.ts';
export type TransportMode = 'train' | 'tram' | 'bus' | 'ship' | 'cableway';
export interface SpeedPreset {
  label: string;
  kmh: number;
}
export interface Settings {
  stepFree: boolean;
  fewerStairs: boolean;
  noEscalators: boolean;
  wheelchair: boolean;
  walkKmh: number;
  autoSpeed: boolean;
  avoidHills: boolean;
  ignoreHills: boolean;
  flatterChanges: boolean;
  extraChangeMin: number;
  maxWalkMin: number;
  lessWalking: boolean;
  fewerChanges: boolean;
  lessOutside: boolean;
  modes: TransportMode[] | null;
  mapHidden: MapGroupKey[];
  liveVehicles: boolean;
  stations3dMap: boolean;
  buildings3d: boolean;
  firstPerson: boolean;
  twoFingerTurn: boolean;
  alternativeSettings: boolean;
  alightBuzz: boolean;
  tripNotice: boolean;
  newcomer: boolean;
  lowVision: boolean;
  freeFood: boolean;
  women: boolean;
  adaptiveSport: boolean;
  devOptions: boolean;
  fareTracking: boolean;
  searchHistory: boolean;
}
export const MODES: TransportMode[] = ['train', 'tram', 'bus', 'ship', 'cableway'],
  LAYER_KEYS = MAP_LAYERS.GROUPS.map((g) => g.key);
const FIRST_LAYERS: MapGroupKey[] = ['events', 'toilets', 'water'];
export const DEFAULTS: Settings = {
  stepFree: false,
  fewerStairs: false,
  noEscalators: false,
  wheelchair: false,
  walkKmh: 4.7,
  autoSpeed: false,
  avoidHills: false,
  ignoreHills: false,
  flatterChanges: true,
  extraChangeMin: 0,
  maxWalkMin: 20,
  lessWalking: false,
  fewerChanges: false,
  lessOutside: false,
  modes: null,
  mapHidden: LAYER_KEYS.filter((k) => !FIRST_LAYERS.includes(k)),
  liveVehicles: false,
  stations3dMap: true,
  buildings3d: true,
  firstPerson: false,
  twoFingerTurn: true,
  alternativeSettings: false,
  alightBuzz: true,
  tripNotice: true,
  newcomer: false,
  lowVision: false,
  freeFood: false,
  women: false,
  adaptiveSport: false,
  fareTracking: false,
  searchHistory: true,
  devOptions: false,
};
export const SPEED_PRESETS: SpeedPreset[] = (
  [
    ['Slow', 3],
    ['Relaxed', 4],
    ['Normal', 4.7],
    ['Brisk', 5.5],
    ['Fast', 6.5],
  ] as const
).map(([label, kmh]) => ({ label, kmh }));
export const STEPPERS = { extraChangeMin: { min: 0, max: 15, step: 1 }, maxWalkMin: { min: 5, max: 60, step: 5 } };
export const EVENT_TAGS = {
  newcomer: ['newcomers', 'language'],
  lowVision: ['blind-low-vision'],
  freeFood: ['free-food'],
  women: ['women'],
  adaptiveSport: ['adaptive-sport'],
};
export type FlagKey = { [K in keyof Settings]: Settings[K] extends boolean ? K : never }[keyof Settings];
export type StepperKey = keyof typeof STEPPERS;
export type EventKey = keyof typeof EVENT_TAGS;
export const nearestPreset = (kmh: number) =>
  SPEED_PRESETS.reduce((best, p, i) => (Math.abs(p.kmh - kmh) < Math.abs(SPEED_PRESETS[best].kmh - kmh) ? i : best), 0);
function clean(saved: Record<string, unknown>) {
  const s = { ...DEFAULTS },
    pick = <T>(all: T[], v: unknown) => (Array.isArray(v) ? all.filter((x) => v.includes(x)) : null);
  for (const k in DEFAULTS)
    if (typeof DEFAULTS[k as keyof Settings] === 'boolean' && typeof saved[k] === 'boolean') s[k as FlagKey] = saved[k];
  if (typeof saved.walkKmh === 'number' && saved.walkKmh > 0)
    s.walkKmh = SPEED_PRESETS[nearestPreset(saved.walkKmh)].kmh;
  if (s.avoidHills && s.ignoreHills) s.ignoreHills = false;
  for (const [k, r] of Object.entries(STEPPERS) as [StepperKey, { min: number; max: number }][])
    if (Number.isInteger(saved[k]) && (saved[k] as number) >= r.min && (saved[k] as number) <= r.max)
      s[k] = saved[k] as number;
  const hidden = pick(LAYER_KEYS, saved.mapHidden),
    modes = pick(MODES, saved.modes);
  if (hidden) s.mapHidden = hidden;
  if (modes) s.modes = modes.length && modes.length < MODES.length ? modes : null;
  return s;
}
const OLD_EVENTS_KEY = jsonKey<unknown[] | null>(EVENT_PREFERENCES, {
  clean: (v) => (Array.isArray(v) ? v : null),
  default: () => null,
});
export const SETTINGS_KEY = defineKey<Settings>(SETTINGS_NAME, {
  parse(raw) {
    let saved: Record<string, unknown>;
    try {
      saved = JSON.parse(raw);
    } catch {
      return { ...DEFAULTS };
    }
    if (!saved || typeof saved !== 'object') return undefined;
    const s = clean(saved);
    return !saved.walkChanges && s.extraChangeMin === 2 ? { ...s, extraChangeMin: 0 } : s;
  },
  serialize: (s) => JSON.stringify({ ...s, walkChanges: true }),
  default() {
    const s = { ...DEFAULTS },
      old = OLD_EVENTS_KEY.get();
    if (old) for (const k in EVENT_TAGS) s[k as EventKey] = EVENT_TAGS[k as EventKey].some((t) => old.includes(t));
    return s;
  },
});
const same = (a: unknown, b: unknown) => a === b || JSON.stringify(a) === JSON.stringify(b);
export function settingsCopy() {
  let state = SETTINGS_KEY.get(),
    known = state;
  const apply = (patch: Partial<Settings>) => {
    const before = state;
    state = { ...state, ...patch };
    return before;
  };
  return {
    get: (): Settings => state,
    pull(): { patch: Partial<Settings>; before: Settings } | null {
      const saved = SETTINGS_KEY.get(),
        patch: Partial<Settings> = {};
      for (const k of Object.keys(DEFAULTS) as (keyof Settings)[])
        if (!same(saved[k], known[k]) && !same(saved[k], state[k])) (patch as Record<string, unknown>)[k] = saved[k];
      known = saved;
      return Object.keys(patch).length ? { patch, before: apply(patch) } : null;
    },
    set(patch: Partial<Settings>): Settings {
      const before = apply(patch);
      if (SETTINGS_KEY.set(state)) known = state;
      return before;
    },
  };
}
