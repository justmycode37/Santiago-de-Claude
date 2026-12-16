// Swisstopo CH/LI tile coverage table lookup (src/map-border-data.ts, docs/map-terrain.md). Pure (shared with workers/Node).
import { BORDER_H, BORDER_RUNS, BORDER_W, BORDER_X, BORDER_Y, BORDER_ZOOM } from './map-border-data.ts';
import { tileOf } from './geo.ts';

export type Side = 'in' | 'out' | 'edge';
let cells: Uint8Array | null = null;
function grid(): Uint8Array {
  if (cells) return cells;
  cells = new Uint8Array(BORDER_W * BORDER_H);
  let at = 0;
  for (const m of BORDER_RUNS.matchAll(/([OEI])([0-9a-z]+)/g)) { const n = parseInt(m[2], 36); cells.fill('OEI'.indexOf(m[1]), at, at + n); at += n; }
  return cells;
}

const known = new Map<number, Side>();
/** Classify tile z/x/y vs swisstopo coverage ('in' | 'out' | 'edge'); finer tiles inherit parent, coarser aggregate children. */
export function tileSide(z: number, x: number, y: number): Side {
  if (z > BORDER_ZOOM) { const s = z - BORDER_ZOOM; return tileSide(BORDER_ZOOM, x >> s, y >> s); }
  const key = (z * 2 ** 14 + x) * 2 ** 14 + y;
  let side = known.get(key);
  if (side) return side;
  const g = grid(), n = 2 ** (BORDER_ZOOM - z), x0 = x * n - BORDER_X, y0 = y * n - BORDER_Y;
  const ax = Math.max(0, x0), ay = Math.max(0, y0), bx = Math.min(BORDER_W, x0 + n), by = Math.min(BORDER_H, y0 + n);
  let seen = ax > x0 || ay > y0 || bx < x0 + n || by < y0 + n ? 1 : 0; // bits: 1 out, 2 edge, 4 in
  for (let r = ay; r < by && seen !== 5 && !(seen & 2); r++) for (let c = ax; c < bx; c++) seen |= 1 << g[r * BORDER_W + c];
  side = seen === 4 ? 'in' : seen === 1 || seen === 0 ? 'out' : 'edge';
  if (known.size > 4000) known.clear();
  known.set(key, side);
  return side;
}
/** True if every touched tile at zoom `min(floor(z), BORDER_ZOOM)` (capped at 4096 tiles) is 'in'. */
export function allInside(w: number, s: number, e: number, n: number, z: number): boolean {
  const zoom = Math.max(0, Math.min(BORDER_ZOOM, Math.floor(z)));
  const [x0, y0] = tileOf([w, n], zoom), [x1, y1] = tileOf([e, s], zoom);
  if (!(x1 >= x0 && y1 >= y0) || (x1 - x0 + 1) * (y1 - y0 + 1) > 4096) return false;
  for (let y = y0; y <= y1; y++) for (let x = x0; x <= x1; x++) if (tileSide(zoom, x, y) !== 'in') return false;
  return true;
}
/** Whether bbox touches swisstopo (`inside`) and/or beyond-border (`beyond`) at BORDER_ZOOM; both true for inverted boxes. */
export function sidesIn(w: number, s: number, e: number, n: number): { inside: boolean; beyond: boolean } {
  const [x0, y0] = tileOf([w, n], BORDER_ZOOM), [x1, y1] = tileOf([e, s], BORDER_ZOOM);
  if (!(x1 >= x0 && y1 >= y0)) return { inside: true, beyond: true };
  const ax = Math.max(0, x0 - BORDER_X), ay = Math.max(0, y0 - BORDER_Y);
  const bx = Math.min(BORDER_W - 1, x1 - BORDER_X), by = Math.min(BORDER_H - 1, y1 - BORDER_Y), g = grid();
  let inside = false, beyond = x0 < BORDER_X || y0 < BORDER_Y || x1 >= BORDER_X + BORDER_W || y1 >= BORDER_Y + BORDER_H;
  for (let r = ay; r <= by && !(inside && beyond); r++)
    for (let c = ax; c <= bx && !(inside && beyond); c++) { const v = g[r * BORDER_W + c]; if (v !== 0) inside = true; if (v !== 2) beyond = true; }
  return { inside, beyond };
}
export const sideAt = (ll: readonly [number, number]): Side => { const [x, y] = tileOf(ll as [number, number], BORDER_ZOOM); return tileSide(BORDER_ZOOM, x, y); };
export function swissTileBox(z: number): [number, number, number, number] {
  const s = BORDER_ZOOM - z;
  return s >= 0 ? [BORDER_X >> s, BORDER_Y >> s, (BORDER_X + BORDER_W - 1) >> s, (BORDER_Y + BORDER_H - 1) >> s]
    : [BORDER_X << -s, BORDER_Y << -s, ((BORDER_X + BORDER_W) << -s) - 1, ((BORDER_Y + BORDER_H) << -s) - 1];
}
