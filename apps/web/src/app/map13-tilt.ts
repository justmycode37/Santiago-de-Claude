// Where a camera has to be so that what it shows fits the tilted map. How far it is tilted is the engine's (engine/rust/crates/map/src/touch.rs). Pure: tests/test_look_map.mts
import { mercX, mercY, tileLat, tileLng, type Ll, type LngLat } from '../geo.ts';
/** By how much what fits a flat map has to be further off to fit the tilted one: steps of zoom, 0 or less. `w`, `h`: half of what it fills, `focal`: in the same px. */
export function roomFor(w: number, h: number, pitch: number, focal: number): number {
  const s = Math.sin((pitch * Math.PI) / 180),
    c = Math.cos((pitch * Math.PI) / 180);
  if (s < 0.001 || (w <= 0 && h <= 0)) return 0;
  const lean = (h * s) / focal;
  return Math.min(0, Math.log2(Math.min(1 / (1 + lean), 1 / (c + lean))));
}
/** A camera's middle that lies aside of what it shows, `times` as far aside (on Mercator's square, where a px is the same everywhere). */
export function asideOf(middle: Ll, center: Ll, times: number): LngLat {
  const [x0, y0] = [mercX(middle[0]), mercY(middle[1])],
    x = x0 + (mercX(center[0]) - x0) * times,
    y = y0 + (mercY(center[1]) - y0) * times;
  return [tileLng(x, 0), tileLat(y, 0)];
}
