// Lazy facade for automatic walking-pace measurement and dev path simulator (src/walk-pace-impl.ts).
import type { Fix } from './gps-filter.ts';
import { SETTINGS } from './settings.ts';
import { load } from './lazy.ts';

interface SimulatedPosition {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: undefined; heading?: undefined };
  timestamp: number;
  simulated: true;
}
export interface WalkPaceHooks {
  map: maplibregl.Map;
  position(pos: SimulatedPosition): void;
  restore(): void;
  onFix(fn: (f: Fix) => void): unknown;
}

let impl: typeof import('./walk-pace-impl.ts')['WALK_PACE'] | null = null;
let loading: Promise<void> | null = null;
let pendingHooks: WalkPaceHooks | null = null;

function ensure(): Promise<void> {
  return (loading ??= load(import.meta.url, () => import('./walk-pace-impl.ts'))
    .then((m) => {
      impl = m.WALK_PACE;
      if (pendingHooks) {
        const h = pendingHooks;
        pendingHooks = null;
        impl.attach(h);
      }
    })
    .catch(() => {
      loading = null;
    }));
}

export const WALK_PACE = {
  attach(h: WalkPaceHooks): void {
    if (impl) return impl.attach(h);
    pendingHooks = h;
    let hasSaved = false;
    try {
      hasSaved = !!localStorage.getItem('walk-pace');
    } catch {}
    if (hasSaved || SETTINGS.prefs().autoSpeed || SETTINGS.prefs().devOptions) {
      const run = () => void ensure();
      typeof requestIdleCallback === 'function' ? requestIdleCallback(run, { timeout: 4000 }) : setTimeout(run, 1500);
    }
    SETTINGS.onOpen(() => void ensure());
    SETTINGS.onChange((patch) => {
      if (
        ('autoSpeed' in patch && SETTINGS.prefs().autoSpeed) ||
        ('devOptions' in patch && SETTINGS.prefs().devOptions)
      )
        void ensure();
    });
  },
  drawing: (): boolean => impl?.drawing() ?? false,
};
