// What the tilted map draws of a train station (app/station-ghost.ts, docs/map-terrain.md): its outline as a ghost,
// outside and in. Made once per station from the same companion data the 3D station view reads (StationSolid): the
// station buildings and canopies as wire outlines, every floor as its outline at its own height (with its walls and
// rooms as a floor plan), stairs, escalators and lifts as the lines that join the floors, tracks under ground. And
// where part of the station lies under ground, the ground over it as frosted glass (the veil): the shape of what lies
// under it, with a soft edge, so what is under it shows through.
//
// Pure geometry, no map and no WebGL: tested by tools/test_station_ghost.mts.

/** What a segment is: the renderer gives each its own width and strength. */
export const GHOST = {
  /** The outside: station buildings, halls, canopies. */
  exterior: 0,
  /** A floor's (or a platform's) outline. */
  floor: 1,
  /** The floor plan: walls and rooms. */
  detail: 2,
  /** What joins the floors: stairs, escalators, ramps, lifts. */
  link: 3,
  /** Tracks under ground. */
  track: 4,
  /** Canopies over the platforms: their edges, quieter than the buildings' silhouette. */
  canopy: 5,
} as const;
export type GhostKind = typeof GHOST[keyof typeof GHOST];

export interface GhostGeometry {
  /** Seven numbers a segment: ax, ay, az, bx, by, bz (local metres, z over level 0) and its kind. First the `under`
   *  segments that reach under ground (drawn before the glass, so they are seen through it), then the others; each
   *  part with the outside last. */
  segments: Float32Array;
  under: number;
  /** The glass ground as triangles: x, y and the veil's strength (0–1) at each corner; empty when nothing lies under ground. */
  veil: Float32Array;
  /** The lowest and the highest z drawn. */
  bottom: number;
  top: number;
}

export interface GhostOptions {
  /** Every shell entry is the station's own (a rail layout's buildings and roofs). Else the shell is the
   *  surroundings too (a modelled station's neighbours): only what stands over the station's floors is kept. */
  ownShell?: boolean;
  /** The real roofs and walls (swissBUILDINGS3D) of a modelled station, when it has them. */
  meshes?: StationShellMesh[];
  /** The station's own floors at and above the street (its platforms and halls, not the squares round it), when the
   *  model says which: a building is the station's where it stands over them. Else the slabs at and above the street. */
  floors?: XY[][];
}

/** Under this z a thing counts as under ground (a track bed lies 1.1 m under its floor). */
const UNDER = -1.5;
/** How far (m) the glass's edge fades out round what lies under it. */
const VEIL_SOFT = 8;
/** The glass is drawn on a grid of at most this many cells (its cells are at least 1.5 m). */
const VEIL_CELLS = 24000;
/** Rings are simplified to this (m): OpenStreetMap's wobbles would only add noise. */
const SIMPLIFY = 0.5;
/** Holes (wells, light shafts) and rooms smaller than this (m²) are left out. */
const MIN_HOLE = 25, MIN_ROOM = 15;
/** Buildings and canopies smaller than this (m²) are kiosks and stair houses on the platforms: left out. */
const MIN_BUILDING = 60;
/** The order the kinds are drawn in: the outside last, over the rest. */
const ORDER = [GHOST.detail, GHOST.track, GHOST.floor, GHOST.link, GHOST.canopy, GHOST.exterior];
/** Tracks under ground are drawn this far (m) past the station's floors under ground: not down the tunnel. */
const TRACK_REACH = 40;
/** A building's vertical edge is drawn where its outline turns more than this. */
const CORNER = 50 * Math.PI / 180, MAX_CORNERS = 8;
/** Two faces of a real roof that meet at less than this are one surface: no line between them. */
const CREASE = Math.cos(40 * Math.PI / 180);
/** A fold sharper than this is the shape of the building (where roof meets wall); a gentler one is a crease on its
 *  roof, drawn as faintly as the floor plan. */
const EDGE = Math.cos(60 * Math.PI / 180);
/** Shorter mesh edges (m) are the facets of a curved roof, not its shape. */
const MIN_CREASE = 1.5;

export function ghostGeometry(solid: StationSolid, opts: GhostOptions = {}): GhostGeometry {
  const out = [ORDER.map((): number[] => []), ORDER.map((): number[] => [])]; // [under ground, over it][kind]
  const seen = new Set<string>();
  let bottom = 0, top = 0;
  const seg = (a: readonly number[], b: readonly number[], kind: GhostKind) => {
    if (a[0] === b[0] && a[1] === b[1] && a[2] === b[2]) return;
    // the same line twice (two slabs' shared edge, a wall along a floor's edge) is drawn once: to 40 cm
    const end = (p: readonly number[]) => `${Math.round(p[0] / 0.4)},${Math.round(p[1] / 0.4)},${Math.round(p[2] / 0.4)}`;
    const ka = end(a), kb = end(b), key = ka < kb ? ka + ' ' + kb : kb + ' ' + ka;
    if (seen.has(key)) return;
    seen.add(key);
    out[Math.min(a[2], b[2]) < UNDER ? 0 : 1][ORDER.indexOf(kind)].push(a[0], a[1], a[2], b[0], b[1], b[2], kind);
    bottom = Math.min(bottom, a[2], b[2]);
    top = Math.max(top, a[2], b[2]);
  };
  const ring = (r: XY[], z: number, kind: GhostKind) => {
    for (let i = 0; i < r.length; i++) seg([r[i][0], r[i][1], z], [r[(i + 1) % r.length][0], r[(i + 1) % r.length][1], z], kind);
  };
  const line = (l: XY[], z: number, kind: GhostKind) => {
    for (let i = 1; i < l.length; i++) seg([l[i - 1][0], l[i - 1][1], z], [l[i][0], l[i][1], z], kind);
  };

  // Floors over and under the street: each slab's outline at its height, and its larger holes (the wells the stairs
  // go through). The street level is the map's own: its platforms and squares are drawn on it already.
  const street = (level: number) => level === 0;
  for (const s of solid.slabs) {
    const [outer, ...holes] = s.rings;
    if (!outer || outer.length < 3 || street(s.level)) continue;
    ring(simplifyRing(outer), s.z, GHOST.floor);
    for (const h of holes) if (Math.abs(area(h)) >= MIN_HOLE) ring(simplifyRing(h), s.z, GHOST.floor);
  }
  // The floor plan: walls (not the kerbs and railings: the floor's outline and its wells already draw those) and rooms
  for (const w of solid.walls) if (w.kind === 'wall' && !street(w.level)) line(simplifyLine(w.line), w.z, GHOST.detail);
  for (const r of solid.rooms) if (Math.abs(area(r.ring)) >= MIN_ROOM) ring(simplifyRing(r.ring), r.z, GHOST.detail);
  // What joins the floors (not a ramp that stays at street level)
  for (const c of solid.connectors) {
    if (c.kind === 'elevator') {
      if (c.zs.length > 1) seg([c.xy[0], c.xy[1], Math.min(...c.zs)], [c.xy[0], c.xy[1], Math.max(...c.zs)], GHOST.link);
    } else if (c.pts.some((p) => Math.abs(p[2]) > 0.5)) for (let i = 1; i < c.pts.length; i++) seg(c.pts[i - 1], c.pts[i], GHOST.link);
  }
  // Tracks under ground, as far as the station goes (those at street level are on the map already)
  const below = solid.slabs.filter((s) => s.z < UNDER).flatMap((s) => s.rings[0] ?? []);
  if (below.length) {
    const box = bounds(below, TRACK_REACH);
    for (const t of solid.tracks) if (t.z < UNDER) for (const part of clipLine(simplifyLine(t.line), box)) line(part, t.z, GHOST.track);
  }

  // The outside. A modelled station's shell is its surroundings too: a building is the station's where it stands
  // over the station's floors (its platforms and halls; not over a passage under the street, nor on a square)
  const floors = (opts.floors ?? solid.slabs.filter((s) => s.level >= 0 && s.z > -0.5).map((s) => s.rings[0])).filter((r) => r && r.length >= 3);
  const own = (r: XY[]) => opts.ownShell || overlap(r, floors) >= 0.5;
  for (const s of solid.shell) {
    if (s.ring.length < 3 || Math.abs(area(s.ring)) < MIN_BUILDING || !own(s.ring)) continue;
    const r = simplifyRing(s.ring);
    if (s.kind === 'roof') ring(r, s.top, GHOST.canopy); // its edge (its posts would only be noise)
    else prism(r, s.base, s.top, seg);
  }
  for (const c of solid.av?.canopies ?? []) if (Math.abs(area(c.ring)) >= MIN_BUILDING && own(c.ring)) ring(simplifyRing(c.ring), c.top, GHOST.canopy);
  for (const m of opts.meshes ?? []) creases(m, seg);

  // The ground over the floors under it turns to glass
  const veil = veilGrid(solid.slabs.filter((s) => s.z < UNDER).map((s) => s.rings[0]).filter((r) => r && r.length >= 3));
  const under = out[0].flat();
  return { segments: new Float32Array([...under, ...out[1].flat()]), under: under.length / 7, veil, bottom, top };
}

/** A building as a wire box: its outline at the top (and at the bottom when that is not the street, where the map
 *  has it), and its sharpest corners. */
function prism(r: XY[], base: number, top: number, seg: (a: number[], b: number[], kind: GhostKind) => void) {
  const n = r.length;
  for (let i = 0; i < n; i++) {
    const a = r[i], b = r[(i + 1) % n];
    seg([a[0], a[1], top], [b[0], b[1], top], GHOST.exterior);
    if (base < UNDER || base > 0.5) seg([a[0], a[1], base], [b[0], b[1], base], GHOST.exterior);
  }
  const corners = r.map((p, i) => ({ p, turn: turn(r[(i + n - 1) % n], p, r[(i + 1) % n]) }))
    .filter((c) => c.turn > CORNER).sort((x, y) => y.turn - x.turn).slice(0, MAX_CORNERS);
  for (const { p } of corners) seg([p[0], p[1], base], [p[0], p[1], top], GHOST.exterior);
}

/** The edges of a real roof or wall mesh that show its shape: its open borders and where its faces fold. */
function creases(m: StationShellMesh, seg: (a: number[], b: number[], kind: GhostKind) => void) {
  const p = m.positions, idx = m.indices;
  // corners that are the same point (the mesh repeats them per face) are one: keyed by their centimetres
  const ids = new Map<string, number>(), at: number[] = [];
  const id = (i: number) => {
    const k = `${Math.round(p[i * 3] * 100)},${Math.round(p[i * 3 + 1] * 100)},${Math.round(p[i * 3 + 2] * 100)}`;
    let v = ids.get(k);
    if (v == null) { v = at.length; ids.set(k, v); at.push(i); }
    return v;
  };
  const edges = new Map<string, { a: number; b: number; normals: number[][] }>();
  for (let t = 0; t + 2 < idx.length; t += 3) {
    const v = [idx[t], idx[t + 1], idx[t + 2]];
    const [ax, ay, az] = [p[v[0] * 3], p[v[0] * 3 + 1], p[v[0] * 3 + 2]];
    const u = [p[v[1] * 3] - ax, p[v[1] * 3 + 1] - ay, p[v[1] * 3 + 2] - az];
    const w = [p[v[2] * 3] - ax, p[v[2] * 3 + 1] - ay, p[v[2] * 3 + 2] - az];
    const nx = u[1] * w[2] - u[2] * w[1], ny = u[2] * w[0] - u[0] * w[2], nz = u[0] * w[1] - u[1] * w[0];
    const len = Math.hypot(nx, ny, nz);
    if (len < 1e-6) continue;
    const normal = [nx / len, ny / len, nz / len];
    const c = v.map(id);
    for (let e = 0; e < 3; e++) {
      const a = Math.min(c[e], c[(e + 1) % 3]), b = Math.max(c[e], c[(e + 1) % 3]);
      if (a === b) continue;
      const k = a + ':' + b;
      const edge = edges.get(k);
      if (edge) edge.normals.push(normal); else edges.set(k, { a, b, normals: [normal] });
    }
  }
  const pt = (v: number) => [p[at[v] * 3], p[at[v] * 3 + 1], p[at[v] * 3 + 2]];
  for (const { a, b, normals } of edges.values()) {
    // a fold: the faces on its two sides turn away from each other (either way round: meshes are not consistently wound)
    const dot = normals.length === 2 ? Math.abs(normals[0][0] * normals[1][0] + normals[0][1] * normals[1][1] + normals[0][2] * normals[1][2]) : 0;
    const pa = pt(a), pb = pt(b);
    const onStreet = Math.abs(pa[2]) < 0.6 && Math.abs(pb[2]) < 0.6; // its foot: the map has it
    if (dot >= CREASE || onStreet || Math.hypot(pa[0] - pb[0], pa[1] - pb[1], pa[2] - pb[2]) < MIN_CREASE) continue;
    seg(pa, pb, dot < EDGE ? GHOST.exterior : GHOST.detail);
  }
}

/** How much of ring `r` lies over any of `floors` (0–1), from a grid of points in it. */
export function overlap(r: XY[], floors: XY[][]): number {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const [x, y] of r) { minX = Math.min(minX, x); minY = Math.min(minY, y); maxX = Math.max(maxX, x); maxY = Math.max(maxY, y); }
  const near = floors.filter((f) => f.some(([x, y]) => x >= minX - 200 && x <= maxX + 200 && y >= minY - 200 && y <= maxY + 200));
  let inside = 0, over = 0;
  const N = 8;
  for (let i = 0; i < N; i++) for (let j = 0; j < N; j++) {
    const q: XY = [minX + (maxX - minX) * (i + 0.5) / N, minY + (maxY - minY) * (j + 0.5) / N];
    if (!inRing(q, r)) continue;
    inside++;
    if (near.some((f) => inRing(q, f))) over++;
  }
  return inside ? over / inside : 0;
}

/** The box around points, grown by `pad`: [minX, minY, maxX, maxY]. */
function bounds(points: XY[], pad: number): [number, number, number, number] {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const [x, y] of points) { minX = Math.min(minX, x); minY = Math.min(minY, y); maxX = Math.max(maxX, x); maxY = Math.max(maxY, y); }
  return [minX - pad, minY - pad, maxX + pad, maxY + pad];
}

/** The pieces of a polyline inside a box (Liang–Barsky on each segment). */
export function clipLine(l: XY[], [x0, y0, x1, y1]: [number, number, number, number]): XY[][] {
  const parts: XY[][] = [];
  let cur: XY[] = [];
  for (let i = 1; i < l.length; i++) {
    const [ax, ay] = l[i - 1], [bx, by] = l[i];
    const dx = bx - ax, dy = by - ay;
    let t0 = 0, t1 = 1, ok = true;
    for (const [p, q] of [[-dx, ax - x0], [dx, x1 - ax], [-dy, ay - y0], [dy, y1 - ay]]) {
      if (p === 0) { if (q < 0) ok = false; continue; }
      const t = q / p;
      if (p < 0) t0 = Math.max(t0, t); else t1 = Math.min(t1, t);
    }
    if (!ok || t0 > t1) { if (cur.length > 1) parts.push(cur); cur = []; continue; }
    const a: XY = [ax + dx * t0, ay + dy * t0], b: XY = [ax + dx * t1, ay + dy * t1];
    if (t0 > 0 && cur.length > 1) { parts.push(cur); cur = []; }
    if (!cur.length) cur.push(a);
    cur.push(b);
    if (t1 < 1) { parts.push(cur); cur = []; }
  }
  if (cur.length > 1) parts.push(cur);
  return parts;
}

function inRing([x, y]: XY, r: XY[]): boolean {
  let c = false;
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) {
    const [xi, yi] = r[i], [xj, yj] = r[j];
    if ((yi > y) !== (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) c = !c;
  }
  return c;
}

function area(r: XY[]): number {
  let s = 0;
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) s += (r[j][0] - r[i][0]) * (r[j][1] + r[i][1]);
  return s / 2;
}

/** The angle a polyline turns by at b (0: straight on). */
function turn(a: XY, b: XY, c: XY): number {
  const d = Math.atan2(c[1] - b[1], c[0] - b[0]) - Math.atan2(b[1] - a[1], b[0] - a[0]);
  return Math.abs(Math.atan2(Math.sin(d), Math.cos(d)));
}

/** Douglas–Peucker. */
export function simplifyLine(l: XY[], tol = SIMPLIFY): XY[] {
  if (l.length < 3) return l;
  const keep = new Uint8Array(l.length);
  keep[0] = keep[l.length - 1] = 1;
  const stack: [number, number][] = [[0, l.length - 1]];
  while (stack.length) {
    const [i, j] = stack.pop()!;
    const [ax, ay] = l[i], [bx, by] = l[j];
    const dx = bx - ax, dy = by - ay, len = Math.hypot(dx, dy);
    let far = -1, worst = tol;
    for (let k = i + 1; k < j; k++) {
      const d = len ? Math.abs(dy * l[k][0] - dx * l[k][1] + bx * ay - by * ax) / len : Math.hypot(l[k][0] - ax, l[k][1] - ay);
      if (d > worst) { worst = d; far = k; }
    }
    if (far >= 0) { keep[far] = 1; stack.push([i, far], [far, j]); }
  }
  return l.filter((_, i) => keep[i]);
}
function simplifyRing(r: XY[], tol = SIMPLIFY): XY[] {
  if (r.length < 5) return r;
  // split at the point farthest from the first, so both halves have fixed ends
  let far = 0, d = -1;
  for (let i = 1; i < r.length; i++) { const e = Math.hypot(r[i][0] - r[0][0], r[i][1] - r[0][1]); if (e > d) { d = e; far = i; } }
  const a = simplifyLine(r.slice(0, far + 1), tol), b = simplifyLine([...r.slice(far), r[0]], tol);
  const s = [...a, ...b.slice(1, -1)];
  return s.length >= 3 ? s : r;
}

/** The glass over `rings`: full over them, fading out over VEIL_SOFT metres round them. They are filled into a grid
 *  (row by row), blurred, and the grid made into triangles: x, y and the strength at each corner. Inside, whole runs of
 *  full cells along a row are one quad. */
export function veilGrid(rings: XY[][]): Float32Array {
  if (!rings.length) return new Float32Array(0);
  const [x0, y0, x1, y1] = bounds(rings.flat(), VEIL_SOFT * 1.5);
  const cell = Math.max(1.5, Math.sqrt((x1 - x0) * (y1 - y0) / VEIL_CELLS));
  const nx = Math.ceil((x1 - x0) / cell), ny = Math.ceil((y1 - y0) / cell);
  let grid: Float32Array = new Float32Array(nx * ny);
  // fill: each row's crossings with every ring, inside between pairs (each ring on its own, so overlaps stay full)
  for (let j = 0; j < ny; j++) {
    const y = y0 + (j + 0.5) * cell;
    for (const r of rings) {
      const xs: number[] = [];
      for (let i = 0, k = r.length - 1; i < r.length; k = i++) {
        const [ax, ay] = r[k], [bx, by] = r[i];
        if ((ay > y) !== (by > y)) xs.push(ax + (y - ay) / (by - ay) * (bx - ax));
      }
      xs.sort((a, b) => a - b);
      for (let i = 0; i + 1 < xs.length; i += 2) {
        const from = Math.max(0, Math.ceil((xs[i] - x0) / cell - 0.5)), to = Math.min(nx - 1, Math.floor((xs[i + 1] - x0) / cell - 0.5));
        for (let c = from; c <= to; c++) grid[j * nx + c] = 1;
      }
    }
  }
  // blur: three box passes each way are close to a Gaussian
  const radius = Math.max(1, Math.round(VEIL_SOFT / cell / 2));
  for (let pass = 0; pass < 3; pass++) grid = boxBlur(boxBlur(grid, nx, ny, radius, true), nx, ny, radius, false);
  // full where the floors are, fading out round them
  const a = (i: number, j: number) => Math.min(1, grid[j * nx + i] * 2);
  const v: number[] = [];
  const quad = (i0: number, j: number, i1: number) => {
    const xa = x0 + (i0 + 0.5) * cell, xb = x0 + (i1 + 0.5) * cell, ya = y0 + (j + 0.5) * cell, yb = ya + cell;
    const [p, q, r, t] = [a(i0, j), a(i1, j), a(i1, j + 1), a(i0, j + 1)];
    v.push(xa, ya, p, xb, ya, q, xb, yb, r, xa, ya, p, xb, yb, r, xa, yb, t);
  };
  for (let j = 0; j + 1 < ny; j++) {
    for (let i = 0; i + 1 < nx; i++) {
      const full = (k: number) => a(k, j) >= 1 && a(k, j + 1) >= 1;
      if (full(i) && full(i + 1)) {
        let end = i + 1;
        while (end + 1 < nx && full(end + 1)) end++;
        quad(i, j, end);
        i = end - 1;
      } else if (Math.max(a(i, j), a(i + 1, j), a(i, j + 1), a(i + 1, j + 1)) > 0.01) quad(i, j, i + 1);
    }
  }
  return new Float32Array(v);
}

function boxBlur(g: Float32Array, nx: number, ny: number, r: number, alongX: boolean): Float32Array {
  const out = new Float32Array(g.length);
  const [n, m] = alongX ? [nx, ny] : [ny, nx];
  const at = (line: number, k: number) => (alongX ? line * nx + k : k * nx + line);
  for (let line = 0; line < m; line++) {
    let sum = 0;
    for (let k = -r; k <= r; k++) if (k >= 0 && k < n) sum += g[at(line, k)];
    for (let k = 0; k < n; k++) {
      out[at(line, k)] = sum / (2 * r + 1);
      if (k + r + 1 < n) sum += g[at(line, k + r + 1)];
      if (k - r >= 0) sum -= g[at(line, k - r)];
    }
  }
  return out;
}
