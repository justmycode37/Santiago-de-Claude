import { STARTUP } from './startup-policy.ts';
import { rulesNow } from './rules.ts';
import type { Hills, Mode, Stairs } from './kante-api.ts';
import { MAP_LAYERS, type MapGroupKey } from './map-layers.ts';
import { readRaw, textKey } from './store.ts';
import { SETTINGS as SETTINGS_NAME } from './storage-names.ts';
export type TransportMode = (typeof STARTUP.modes)[number];
export interface SpeedPreset {
  label: string;
  kmh: number;
}
type Defaults = typeof STARTUP.defaults;
type WebDefaults = Omit<Defaults, 'language' | 'appearance' | 'tripNotice' | 'map3d' | 'haptics'>;
export type Settings = {
  -readonly [K in keyof WebDefaults]: K extends 'mapHidden'
    ? MapGroupKey[]
    : K extends 'modes'
      ? TransportMode[] | null
      : WebDefaults[K] extends boolean
        ? boolean
        : number;
};

export const MODES: TransportMode[] = [...STARTUP.modes],
  LAYER_KEYS = MAP_LAYERS.GROUPS.map((g) => g.key);
const FIRST_LAYERS = new Set<string>(STARTUP.visibleLayers);
// The web app stores language and appearance independently, and has no native notification or haptic switches.
type Stored = Settings & Pick<Defaults, 'language' | 'appearance' | 'tripNotice' | 'map3d' | 'haptics'>;
const webSettings = ({ language, appearance, tripNotice, map3d, haptics, ...settings }: Stored) => settings;
export const DEFAULTS = webSettings({
  ...STARTUP.defaults,
  mapHidden: LAYER_KEYS.filter((k) => !FIRST_LAYERS.has(k)),
});
const paceLabels = ['Slow', 'Relaxed', 'Normal', 'Brisk', 'Fast'];
export const SPEED_PRESETS: SpeedPreset[] = STARTUP.paces.map((kmh, i) => ({ label: paceLabels[i], kmh }));
export const STEPPERS = {
  extraChangeMin: { min: 0, max: STARTUP.maxExtra, step: 1 },
  maxWalkMin: { min: STARTUP.minWalk, max: STARTUP.maxWalk, step: 5 },
};
export type FlagKey = { [K in keyof Settings]: Settings[K] extends boolean ? K : never }[keyof Settings];
export type StepperKey = keyof typeof STEPPERS;
export interface RoutingOptions {
  walkSpeed: number;
  stairs: Stairs;
  escalators: boolean;
  wheelchair: boolean;
  hills: Hills;
  flatterChanges: boolean;
  transferMarginS: number;
  maxWalkMin: number;
  modes?: Mode[];
  maxTransfers?: number;
}
interface Resolved {
  saved: Settings;
  effective: Pick<Settings, 'stepFree' | 'fewerStairs' | 'noEscalators' | 'flatterChanges'>;
  options: RoutingOptions;
  eventTags: string[];
  paceIndex: number;
}

/** Keep the independent switches for storage. Only journeys use the derived accessibility constraints. */
export function resolveSettings(saved: unknown, reset?: 'all' | 'travel'): Resolved {
  const rules = rulesNow();
  if (!rules) throw new Error('Preferences require the local Rust client');
  const answer = rules<Resolved & { saved: Stored }>('preferences', { saved, layers: LAYER_KEYS, reset });
  return { ...answer, saved: webSettings(answer.saved) };
}

export const settingsReset = (current: Settings) => resolveSettings(current, 'all').saved;

export const SETTINGS_KEY = textKey(SETTINGS_NAME);
function readSettings() {
  const raw = readRaw(SETTINGS_NAME);
  if (raw === undefined) return undefined;
  let saved: unknown;
  try {
    saved = raw === null ? {} : JSON.parse(raw);
  } catch {
    saved = null;
  }
  return resolveSettings(saved);
}

const same = (a: unknown, b: unknown) => a === b || JSON.stringify(a) === JSON.stringify(b);
export function settingsCopy() {
  const initial = readSettings();
  let readable = initial !== undefined,
    state = initial ?? resolveSettings(null),
    known = state.saved;
  const apply = (patch: Partial<Settings>) => {
    const before = state.saved;
    state = resolveSettings({ ...before, ...patch });
    return before;
  };
  return {
    get: () => state.saved,
    resolved: () => state,
    pull(): { patch: Partial<Settings>; before: Settings } | null {
      const saved = readSettings()?.saved;
      readable = saved !== undefined;
      if (!saved) return null;
      const patch: Partial<Settings> = {};
      for (const k of Object.keys(DEFAULTS) as (keyof Settings)[])
        if (!same(saved[k], known[k]) && !same(saved[k], state.saved[k]))
          (patch as Record<string, unknown>)[k] = saved[k];
      known = saved;
      return Object.keys(patch).length ? { patch, before: apply(patch) } : null;
    },
    set(patch: Partial<Settings>): Settings {
      const before = apply(patch);
      if (readable && SETTINGS_KEY.set(JSON.stringify(state.saved))) known = state.saved;
      return before;
    },
  };
}
