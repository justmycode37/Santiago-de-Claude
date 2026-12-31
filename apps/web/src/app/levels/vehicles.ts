// The vehicles while one looks at a level of a station: those of the level stand on its tracks, as clear as above the ground; those of the others are not in the way (sight.ts).
import { looksInto, type Looked } from '../live-vehicles.ts';
import type { StoodCoach } from '../../live.ts';
import { EARTH_M } from './cut.ts';
import * as pit from './pit.ts';
import { lookAt, type Look } from './sight.ts';

/** What joins two parts (kante-coach). */
const JOINT = 64;
/** The vehicles' metres are round another place, and those of the maps' globe (vehicle_map/coaches.rs). */
const EQUATOR_M = 40075016.686,
  cos = (lat: number) => Math.cos((lat * Math.PI) / 180);
/** How far each of them counts as being on the level, and when that was asked. */
let stays = new Map<string, { on: number; at: number }>();

/** What is seen of a vehicle's parts, which of them are in a `tunnel` told by their numbers. @returns null: no level is open */
function into(parts: StoodCoach[], tunnel: boolean[], zero: LngLat, key: string, isMarked: boolean): Looked | null {
  const now = pit.open();
  if (!now) return null;
  const { scene } = now,
    at = performance.now(),
    was = stays.get(key),
    // (what was there before the level was opened goes with it)
    since = was ? (at - was.at) / 1000 : now.isNew ? 0 : -1,
    round = { k: (EARTH_M * cos(scene.origin[1])) / (EQUATOR_M * cos(zero[1])), at: pit.metresIn(scene, zero) },
    all = parts.map(({ part, rear: [ax, ay, az], front: [bx, by, bz], flags, ...c }) => ({
      ...{ ...c, ax, ay, az, bx, by, bz, isUnder: !!tunnel[part], isBar: (flags & JOINT) > 0 },
    })),
    seen = lookAt({ ...now, eye: pit.eyeIn(scene, now.sea) } satisfies Look, round, all, {
      ...{ isMarked, on: was?.on ?? 0, since },
    });
  stays.set(key, { on: seen.on, at });
  return {
    gone: seen.parts.map((p) => p.there <= 0),
    heights: seen.parts.map((p) => [p.za, p.zb]),
    tunnel: seen.parts.map((p, i) => !!tunnel[parts[i].part] && p.clear[0] + p.clear[1] < 1),
    badge: seen.badge,
    isComing: seen.isComing,
  };
}
const isOpen = () => {
  const is = !!pit.open();
  if (!is && stays.size) stays = new Map();
  return is;
};
export const start = () => looksInto({ isOpen, into });
