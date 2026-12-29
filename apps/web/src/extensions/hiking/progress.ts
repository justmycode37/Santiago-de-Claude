// The hike rule runs in the local rules.wasm. Only its latest answer lives with the open trail.
import { cumKm, type Ll } from '../../geo.ts';
import type { Fix } from '../../gps-filter.ts';
import type { Rules } from '../../rules.ts';

export interface Heights {
  hs: number[];
  kms: number[];
}
export interface Walk {
  state: { seen: number; at: Fix; off: number | null; unseen: number };
  waiting?: boolean;
  off?: boolean;
  progress?: {
    fraction: number;
    left: number;
    gone: number;
    reverse: boolean;
    arrived: boolean;
    climb: { height: number; up: number; down: number; minutes: number } | null;
  };
}

export function trail(points: readonly Ll[], gap = 0) {
  const km = cumKm(points);
  return { line: points.map(([lon, lat], i) => [lon, lat, km[i]]), gap };
}

export function follow(
  ask: Rules,
  path: ReturnType<typeof trail>,
  walk: Walk | null,
  fix: Fix | null,
  now: number,
  profile: Heights,
  speed: number,
): Walk | null {
  return ask('hike', {
    ...path,
    state: walk?.state,
    fix: fix && { ll: fix.ll, t: fix.t, acc: fix.acc },
    now,
    heights: profile.hs.map((h, i) => [profile.kms[i], h]),
    speed,
  });
}
