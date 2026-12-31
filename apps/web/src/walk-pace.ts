// Lazy facade for automatic walking-pace measurement and dev path simulator (src/walk-pace-impl.ts).
import type { Fix } from './gps-filter.ts';
import type { MapEngine } from './map-engine/map-engine.ts';
import { SETTINGS } from './settings.ts';
import { load } from './lazy.ts';
import { loadRules } from './rules.ts';
import { textKey } from './store.ts';

interface SimulatedPosition {
  coords: { longitude: number; latitude: number; accuracy: number; speed?: undefined; heading?: undefined };
  timestamp: number;
  simulated: true;
}
interface WalkPaceHooks {
  map: MapEngine;
  position(pos: SimulatedPosition): void;
  restore(): void;
  onFix(fn: (f: Fix) => void): unknown;
}

const savedPace = textKey('walk-pace');
let impl: typeof import('./walk-pace-impl.ts')['WALK_PACE'] | null = null;
let loading: Promise<void> | null = null;
let pendingHooks: WalkPaceHooks | null = null;

function ensure(): Promise<void> {
  return (loading ??= loadRules()
    .then(() => load(import.meta.url, () => import('./walk-pace-impl.ts')))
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
    const hasSaved = !!savedPace.get();
    if (hasSaved || SETTINGS.prefs().autoSpeed || SETTINGS.prefs().devOptions) {
      const run = () => void ensure();
      typeof requestIdleCallback === 'function' ? requestIdleCallback(run, { timeout: 4000 }) : setTimeout(run, 1500);
    }
    SETTINGS.onOpen(() => void ensure());
    SETTINGS.onChange((patch, by, before) => {
      // Erasure must work even during a failed or delayed rules download.
      if (
        !impl &&
        !by &&
        before &&
        ((before.autoSpeed && !SETTINGS.prefs().autoSpeed) || before.walkKmh !== SETTINGS.prefs().walkKmh)
      ) {
        savedPace.remove();
      }
      if (
        ('autoSpeed' in patch && SETTINGS.prefs().autoSpeed) ||
        ('devOptions' in patch && SETTINGS.prefs().devOptions)
      )
        void ensure();
    });
  },
  drawing: (): boolean => impl?.drawing() ?? false,
};
