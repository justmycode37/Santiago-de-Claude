// The vehicles while one looks at a level of a station: those of the level stand on its tracks, as clear as above the ground; those of the others are not in the way (sight.ts).
import { looksInto, type Looked } from '../live-vehicles.ts';
import { JOINT } from '../model-shaders.ts';
import type { Coach } from '../traffic.ts';
import { EARTH_M } from './cut.ts';
import * as pit from './pit.ts';
import { lookAt, type Look } from './sight.ts';

/** The vehicles' metres are round another place, and those of the maps' globe (vehicle_map/coaches.rs). */
const EQUATOR_M = 40075016.686,
  cos = (lat: number) => Math.cos((lat * Math.PI) / 180);
/** How far each of them counts as being on the level, and when that was asked. */
let stays = new Map<string, { on: number; at: number }>();

/** Changes a vehicle's parts to what is seen of them. @returns null: no level is open */
export function look(parts: Coach[], zero: LngLat, key: string, isMarked: boolean): Looked | null {
  const now = pit.open();
  if (!now) {
    if (stays.size) stays = new Map();
    return null;
  }
  const { scene } = now,
    at = performance.now(),
    was = stays.get(key),
    // (what was there before the level was opened goes with it)
    since = was ? (at - was.at) / 1000 : now.isNew ? 0 : -1,
    round = { k: (EARTH_M * cos(scene.origin[1])) / (EQUATOR_M * cos(zero[1])), at: pit.metresIn(scene, zero) },
    all = parts.map((c) => ({ ...c, isUnder: c.shut >= 0.5, isBar: (c.flags & JOINT) > 0 })),
    seen = lookAt({ ...now, eye: pit.eyeIn(scene, now.sea) } satisfies Look, round, all, {
      ...{ isMarked, on: was?.on ?? 0, since },
    });
  stays.set(key, { on: seen.on, at });
  seen.parts.forEach((p, i) => {
    const c = parts[i];
    [c.az, c.bz] = [p.za, p.zb];
    c.there *= p.there;
    c.shut *= 1 - (p.clear[0] + p.clear[1]) / 2;
  });
  return { gone: seen.parts.map((p) => p.there <= 0), badge: seen.badge, isComing: seen.isComing };
}
export const start = () => looksInto(look);
