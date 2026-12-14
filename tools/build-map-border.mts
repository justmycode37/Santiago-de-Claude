// Makes src/map-border-data.ts: for every tile of zoom 14 round Switzerland, whether swisstopo's base map covers it
// whole, in part or not at all. The map asks it before it fetches a tile (src/map-border.ts, src/map-tiles.ts):
// swisstopo's tiles end at the border of Switzerland and Liechtenstein, and the other base map (src/map-outside.ts)
// is not needed inside it.
//
//   node tools/build-map-border.mts          writes src/map-border-data.ts
//
// From swisstopo's own tiles, so the table follows where its data ends: its layer `administrative_unit` has the
// polygons of Switzerland and Liechtenstein (iso_a2 CH, LI). Zoom 8 (some 16 tiles, fetched one after the other, each
// once: kept in node_modules/.cache/map-border/): its border is within some 50 m of zoom 14's, and a tile within
// MARGIN_M of it counts as on the border.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { inRings, tileRings } from '../src/vector-lines.ts';
import { tileOf } from '../src/geo.ts';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const TILES = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/{z}/{x}/{y}.pbf';
const CACHE = path.join(ROOT, 'node_modules/.cache/map-border');
/** Switzerland and Liechtenstein with room to spare [west, south, east, north]. */
const BOX = [5.85, 45.75, 10.6, 47.9];
const FROM = 8, TO = 14, PER = 2 ** (TO - FROM);
/** A tile this near the border (m) is on it: the border at zoom 8 is not quite the one the finer tiles are cut at. */
const MARGIN_M = 250;
/** How far (tile units, some 80 m) to either side of a piece of border a point is looked at, to tell whether the data
 *  ends there: more than the two countries' versions of their common border differ by. */
const ASIDE = 3;

async function tile(z: number, x: number, y: number): Promise<Uint8Array> {
  const file = path.join(CACHE, `${z}-${x}-${y}.pbf`);
  if (fs.existsSync(file)) return fs.readFileSync(file);
  const r = await fetch(TILES.replace('{z}', String(z)).replace('{x}', String(x)).replace('{y}', String(y)), { headers: { 'User-Agent': 'map-border-build' } });
  if (!r.ok) throw new Error(`${z}/${x}/${y}: ${r.status}`);
  const b = new Uint8Array(await r.arrayBuffer());
  fs.mkdirSync(CACHE, { recursive: true });
  fs.writeFileSync(file, b);
  await new Promise((done) => setTimeout(done, 300)); // (one after the other, with a pause)
  return b;
}

const [tx0, ty0] = tileOf([BOX[0], BOX[3]], FROM), [tx1, ty1] = tileOf([BOX[2], BOX[1]], FROM);
const x0 = tx0 * PER, y0 = ty0 * PER, w = (tx1 - tx0 + 1) * PER, h = (ty1 - ty0 + 1) * PER;
/** 0: no swisstopo data; 1: on the border; 2: all of it. */
const grid = new Uint8Array(w * h);
for (let ty = ty0; ty <= ty1; ty++) {
  for (let tx = tx0; tx <= tx1; tx++) {
    // each country's rings apart: the border between the two is not where the data ends
    const bytes = await tile(FROM, tx, ty);
    const lands = ['CH', 'LI'].map((c) => tileRings(bytes, 'administrative_unit', 'iso_a2', new Set([c])));
    const extent = lands[0].extent, rings = lands.map((l) => l.rings).filter((r) => r.length);
    if (!rings.length) continue;
    const cell = extent / PER;
    // (metres a tile unit at this tile's latitude)
    const lat = (Math.atan(Math.sinh(Math.PI * (1 - (2 * (ty + 0.5)) / 2 ** FROM))) * 180) / Math.PI;
    const m = MARGIN_M / ((40075016.7 * Math.cos((lat * Math.PI) / 180)) / 2 ** FROM / extent);
    for (let cy = 0; cy < PER; cy++) {
      for (let cx = 0; cx < PER; cx++) {
        const ax = cx * cell - m, ay = cy * cell - m, bx = (cx + 1) * cell + m, by = (cy + 1) * cell + m;
        grid[(ty - ty0) * PER * w + cy * w + (tx - tx0) * PER + cx] = crosses(rings, ax, ay, bx, by) ? 1 : inside(rings, (ax + bx) / 2, (ay + by) / 2) ? 2 : 0;
      }
    }
  }
}

/** In one of the countries (each its own rings). */
function inside(lands: number[][][], x: number, y: number): boolean { return lands.some((rings) => inRings(rings, x, y)); }
/** Whether the data's edge touches the box: a segment of a country's rings with one side outside both countries (the
 *  border between Switzerland and Liechtenstein has a country on either side). */
function crosses(lands: number[][][], ax: number, ay: number, bx: number, by: number): boolean {
  for (const rings of lands) {
    for (const r of rings) {
      for (let i = 0, j = r.length - 2; i < r.length; j = i, i += 2) {
        const x1 = r[j], y1 = r[j + 1], dx = r[i] - x1, dy = r[i + 1] - y1;
        // Liang–Barsky: the part of the segment inside the box
        let t0 = 0, t1 = 1, out = false;
        for (const [p, q] of [[-dx, x1 - ax], [dx, bx - x1], [-dy, y1 - ay], [dy, by - y1]]) {
          if (p === 0) { if (q < 0) { out = true; break; } continue; }
          const t = q / p;
          if (p < 0) { if (t > t1) { out = true; break; } if (t > t0) t0 = t; } else { if (t < t0) { out = true; break; } if (t < t1) t1 = t; }
        }
        if (out || t0 > t1) continue;
        const len = Math.hypot(dx, dy);
        if (!len) continue;
        const mx = x1 + (dx * (t0 + t1)) / 2, my = y1 + (dy * (t0 + t1)) / 2, nx = (-dy / len) * ASIDE, ny = (dx / len) * ASIDE;
        if (!inside(lands, mx + nx, my + ny) || !inside(lands, mx - nx, my - ny)) return true;
      }
    }
  }
  return false;
}

// only the rows and columns with something in them; runs of the same value: its letter, then how many in base 36
let r0 = h, r1 = -1, c0 = w, c1 = -1;
for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) if (grid[y * w + x]) { r0 = Math.min(r0, y); r1 = Math.max(r1, y); c0 = Math.min(c0, x); c1 = Math.max(c1, x); }
const W = c1 - c0 + 1, H = r1 - r0 + 1;
let runs = '', last = -1, n = 0, count = [0, 0, 0];
const flush = () => { if (n) runs += 'OEI'[last] + n.toString(36); };
for (let y = r0; y <= r1; y++) for (let x = c0; x <= c1; x++) {
  const v = grid[y * w + x];
  count[v]++;
  if (v === last) n++; else { flush(); last = v; n = 1; }
}
flush();
const out = `// Made by tools/build-map-border.mts from swisstopo's own tiles: do not edit.
// Where swisstopo's base map has its data, by tiles of zoom ${TO}: ${W} × ${H} of them from ${x0 + c0}/${y0 + r0}, row by row, in runs
// of O (none of it), E (on the border, or within ${MARGIN_M} m of it) and I (all of it), each with its length in base 36.
// ${count[2]} tiles all inside, ${count[1]} on the border.
export const BORDER_ZOOM = ${TO}, BORDER_X = ${x0 + c0}, BORDER_Y = ${y0 + r0}, BORDER_W = ${W}, BORDER_H = ${H};
export const BORDER_RUNS = '${runs}';
`;
fs.writeFileSync(path.join(ROOT, 'src/map-border-data.ts'), out);
console.log(`src/map-border-data.ts: ${W} × ${H} tiles, ${count[2]} inside, ${count[1]} on the border, ${runs.length} characters`);
