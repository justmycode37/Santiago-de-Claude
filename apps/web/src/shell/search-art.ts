// Drawings only the search and the timetable have, made for them: Santiago's pin in the iPhone app's proportions, the turned trip, a via, a tap on the map.
import { icon } from './icons.ts';
const n = (v: number) => +v.toFixed(2);
/** SantiagoPin: a drop with a round eye, filled or as a line. */
export function pinPath(w: number, h: number): string {
  const r = w / 2;
  return `M0 ${n(r)}A${n(r)} ${n(r)} 0 0 1 ${n(w)} ${n(r)}C${n(w)} ${n(r * 1.7)} ${n(r * 1.35)} ${n(h - r * 0.35)} ${n(r)} ${n(h)}C${n(r * 0.65)} ${n(h - r * 0.35)} 0 ${n(r * 1.7)} 0 ${n(r)}Z`;
}
const eye = (r: number, k: number) =>
  `M${n(r * (1 - k))} ${n(r)}a${n(r * k)} ${n(r * k)} 0 1 0 ${n(2 * r * k)} 0a${n(r * k)} ${n(r * k)} 0 1 0 ${n(-2 * r * k)} 0Z`;
export function pin(w: number, h: number, filled = true): SVGSVGElement {
  const el = icon('pin', 24, 'look-pin'),
    r = w / 2;
  for (const [k, v] of [
    ['width', w],
    ['height', h],
    ['viewBox', `0 0 ${w} ${h}`],
  ] as const)
    el.setAttribute(k, String(v));
  el.innerHTML = filled
    ? `<path d="${pinPath(w, h)}${eye(r, 0.36)}" fill="currentColor" fill-rule="evenodd" stroke="none"/>`
    : `<path d="${pinPath(w, h)}" stroke-width="1.8"/><path d="${eye(r, 0.3)}" fill="currentColor" stroke="none"/>`;
  return el;
}
export const SWAP = '<path d="M8 19.5V5M4 9l4-4 4 4M16 4.5V19M12 15l4 4 4-4" stroke-width="1.6"/>';
export const TAP =
  '<path d="M9.2 12.6V6.1a1.6 1.6 0 0 1 3.2 0v4.6l4.6.9a2.4 2.4 0 0 1 1.9 2.7l-.6 3.6a3 3 0 0 1-3 2.6h-2.9a3 3 0 0 1-2.3-1.1l-3.7-4.5a1.5 1.5 0 0 1 2.2-2ZM6.6 8.6a4.6 4.6 0 1 1 8.4 0"/>';
export function drawing(paths: string, size: number) {
  const el = icon('pin', size);
  el.innerHTML = paths;
  return el;
}
