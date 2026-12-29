// The vehicles while one looks at a level of a station, after the iPhone's LevelSight.swift: those of the level stand on its tracks, as clear as above the ground; those of the others are not in the way.
import { looksInto } from '../live-vehicles.ts';
import type { Coach } from '../traffic.ts';
import { EARTH_M } from './cut.ts';
import * as pit from './pit.ts';
import { Sight, type Part } from './rails.ts';

/** The vehicles' metres are round another place, and those of the web map's globe (`round` in traffic.ts). */
const EQUATOR_M = 40075016.686,
  cos = (lat: number) => Math.cos((lat * Math.PI) / 180);

/** Changes a vehicle's parts to what is seen of them. @returns which of them are not there at all; null: it is as it was */
export function look(parts: Coach[], zero: LngLat): boolean[] | null {
  const now = pit.shown();
  if (!now) return null;
  const { scene, floor, sight, sea } = now,
    [x0, y0] = pit.metresIn(scene, zero),
    k = (EARTH_M * cos(scene.origin[1])) / (EQUATOR_M * cos(zero[1])),
    eye = pit.eyeIn(scene, sea),
    s = new Sight(sight, floor, eye);
  const all = parts.map(
    (c): Part => ({ a: [x0 + c.ax * k, y0 + c.ay * k, c.az - sea], b: [x0 + c.bx * k, y0 + c.by * k, c.bz - sea] }),
  );
  if (!eye) {
    const gone = all.map(({ a, b }, i) => !s.seesFlat((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, parts[i].shut >= 0.5)),
      f = sight.floors[floor];
    parts.forEach((c, i) => {
      if (gone[i]) c.there = 0;
      else if (f.holds(all[i].a[0], all[i].a[1])) c.shut = 0;
    });
    return gone;
  }
  const seen = s.parts(all);
  if (!seen) return null;
  seen.forEach((p, i) => {
    const c = parts[i];
    if (!p) return void (c.there = 0);
    c.there *= p.there;
    if (!p.clear) return;
    [c.az, c.bz, c.shut] = [p.za + sea, p.zb + sea, 0];
  });
  return parts.map((c) => c.there <= 0);
}
export const start = () => looksInto(look);
