import { distM } from '../geo.ts';
const PLAN_MS = 120_000;
export const MOVED_M = 150;
/** "5 min", an hour ahead the time itself. */
export const inMinutes = (t: number, now: number, time: (t: number) => string) =>
  ((min) => (min < 1 ? 'Now' : min < 60 ? `${min} min` : time(t)))(Math.round((t - now) / 60000));
/** Asked again after two minutes, after 150 m, or once it is time to have left. */
export const planIsOld = (p: { at: number; from: LngLat; best: { t0: number } | null } | undefined, from: LngLat, now: number, real = Date.now()) =>
  !p || real - p.at > PLAN_MS || distM(p.from, from) > MOVED_M || (!!p.best && p.best.t0 < now - 30_000 && real - p.at > 15_000);
