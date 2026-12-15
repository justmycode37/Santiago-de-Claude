// Where swisstopo's base map has its data: Switzerland and Liechtenstein, to the border (docs/map-terrain.md, "Beyond the border").
// By tile, from a small table made of swisstopo's own tiles (src/map-border-data.ts, tools/build-map-border.mts): the
// map asks it before it fetches a tile of either base map (src/map-tiles.ts), and what reads the base map's tiles
// picks its source by it (the live vehicles' lines, the tunnels, the buildings). Pure: the workers and Node use it too.
import { BORDER_H, BORDER_RUNS, BORDER_W, BORDER_X, BORDER_Y, BORDER_ZOOM } from './map-border-data.ts';
import { tileOf } from './geo.ts';

/** A tile against swisstopo's data: all of it inside ('in'), none of it ('out'), or on the border ('edge'). */
export type Side = 'in' | 'out' | 'edge';

let cells: Uint8Array | null = null;
/** The table as it is used: a number a tile of zoom 14 (0 out, 1 edge, 2 in), row by row. */
function grid(): Uint8Array {
  if (cells) return cells;
  cells = new Uint8Array(BORDER_W * BORDER_H);
  let at = 0;
  for (const m of BORDER_RUNS.matchAll(/([OEI])([0-9a-z]+)/g)) {
    const n = parseInt(m[2], 36);
    cells.fill('OEI'.indexOf(m[1]), at, at + n);
    at += n;
  }
  return cells;
}

const known = new Map<number, Side>();
/**
 * Tile z/x/y against swisstopo's data. A tile finer than the table's zoom is as the one it lies in; a coarser one is
 * 'in' or 'out' only when every tile in it is.
 */
export function tileSide(z: number, x: number, y: number): Side {
  if (z > BORDER_ZOOM) { const s = z - BORDER_ZOOM; return tileSide(BORDER_ZOOM, x >> s, y >> s); }
  const key = (z * 2 ** 14 + x) * 2 ** 14 + y;
  let side = known.get(key);
  if (side) return side;
  const g = grid(), n = 2 ** (BORDER_ZOOM - z);
  // the tiles of the table's zoom in it, and those of them the table has: any other is outside
  const x0 = x * n - BORDER_X, y0 = y * n - BORDER_Y;
  const ax = Math.max(0, x0), ay = Math.max(0, y0), bx = Math.min(BORDER_W, x0 + n), by = Math.min(BORDER_H, y0 + n);
  let seen = ax > x0 || ay > y0 || bx < x0 + n || by < y0 + n ? 1 : 0; // (bits: 1 a tile outside, 2 on the border, 4 inside)
  for (let r = ay; r < by && seen !== 5 && !(seen & 2); r++) {
    for (let c = ax; c < bx; c++) seen |= 1 << g[r * BORDER_W + c];
  }
  side = seen === 4 ? 'in' : seen === 1 || seen === 0 ? 'out' : 'edge';
  if (known.size > 4000) known.clear();
  known.set(key, side);
  return side;
}
/**
 * Whether the box [west, south, east, north] lies whole inside swisstopo's data: every tile of zoom `z` (the table's
 * zoom at most) it touches is 'in'. Not said of a box of very many tiles.
 */
export function allInside(w: number, s: number, e: number, n: number, z: number): boolean {
  const zoom = Math.max(0, Math.min(BORDER_ZOOM, Math.floor(z)));
  const [x0, y0] = tileOf([w, n], zoom), [x1, y1] = tileOf([e, s], zoom);
  if (!(x1 >= x0 && y1 >= y0) || (x1 - x0 + 1) * (y1 - y0 + 1) > 4096) return false;
  for (let y = y0; y <= y1; y++) for (let x = x0; x <= x1; x++) if (tileSide(zoom, x, y) !== 'in') return false;
  return true;
}
/**
 * What the box [west, south, east, north] has of the two base maps, by the table's own tiles (zoom 14, whatever the
 * zoom the box is looked at: a view of Bern from far up is still a view of Switzerland): `inside` some of
 * swisstopo's data (a tile 'in' or on the border), `beyond` ground outside it (a tile 'out' or on the border, or
 * past the table). Both of a box turned round.
 */
export function sidesIn(w: number, s: number, e: number, n: number): { inside: boolean; beyond: boolean } {
  const [x0, y0] = tileOf([w, n], BORDER_ZOOM), [x1, y1] = tileOf([e, s], BORDER_ZOOM);
  if (!(x1 >= x0 && y1 >= y0)) return { inside: true, beyond: true };
  // the tiles of the box that the table has: any other is outside
  const ax = Math.max(0, x0 - BORDER_X), ay = Math.max(0, y0 - BORDER_Y), bx = Math.min(BORDER_W - 1, x1 - BORDER_X), by = Math.min(BORDER_H - 1, y1 - BORDER_Y);
  let inside = false, beyond = x0 < BORDER_X || y0 < BORDER_Y || x1 >= BORDER_X + BORDER_W || y1 >= BORDER_Y + BORDER_H;
  const g = grid();
  for (let r = ay; r <= by && !(inside && beyond); r++) {
    for (let c = ax; c <= bx && !(inside && beyond); c++) {
      const side = g[r * BORDER_W + c]; // (0 out, 1 on the border, 2 in)
      if (side !== 0) inside = true;
      if (side !== 2) beyond = true;
    }
  }
  return { inside, beyond };
}
/** The side of the zoom-14 tile a point is in: 'edge' within a tile or so of the border. */
export function sideAt(ll: readonly [number, number]): Side {
  const [x, y] = tileOf(ll as [number, number], BORDER_ZOOM);
  return tileSide(BORDER_ZOOM, x, y);
}
/** The box round swisstopo's data [west, south, east, north] in tiles of zoom `z` (x and y from, x and y to, inclusive). */
export function swissTileBox(z: number): [x0: number, y0: number, x1: number, y1: number] {
  const s = BORDER_ZOOM - z;
  return s >= 0 ? [BORDER_X >> s, BORDER_Y >> s, (BORDER_X + BORDER_W - 1) >> s, (BORDER_Y + BORDER_H - 1) >> s]
    : [BORDER_X << -s, BORDER_Y << -s, ((BORDER_X + BORDER_W) << -s) - 1, ((BORDER_Y + BORDER_H) << -s) - 1];
}
