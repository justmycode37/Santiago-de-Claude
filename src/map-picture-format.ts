// The kept picture of the map: its stored form, and where it belongs on the screen
import { mercX, mercY } from './geo.ts';

/** `centre`: what is in the middle of the picture. `at`: where on it, in px, the place the map opens at was (a sheet over the map moves that up). `screen`: the screen's size then. */
export interface MapPicture { centre: LngLat; at: [number, number]; zoom: number; w: number; h: number; screen: [number, number]; theme: string; view: string; image: string }
const nums = (v: unknown): v is [number, number] => Array.isArray(v) && v.length === 2 && v.every(Number.isFinite);
export function readPicture(raw: string | null): MapPicture | null {
  if (!raw) return null;
  try {
    const p = JSON.parse(raw) as MapPicture | null;
    return p && nums(p.centre) && nums(p.at) && nums(p.screen) && [p.zoom, p.w, p.h].every(Number.isFinite) && typeof p.theme === 'string' && typeof p.view === 'string'
      && /^data:image\/(webp|jpeg|png);base64,/.test(p.image) ? p : null;
  } catch { return null; }
}
/** How far to move the picture so that `open`, where the map opens now, is where that place was; null when little of it would be left on the screen. */
export function pictureShift(p: MapPicture, open: LngLat): [number, number] | null {
  const world = 512 * 2 ** p.zoom, x = (mercX(open[0]) - mercX(p.centre[0])) * world + p.w / 2, y = (mercY(open[1]) - mercY(p.centre[1])) * world + p.h / 2;
  const dx = Math.round(p.at[0] - x), dy = Math.round(p.at[1] - y);
  return Math.abs(dx) <= p.w / 3 && Math.abs(dy) <= p.h / 3 ? [dx, dy] : null;
}
