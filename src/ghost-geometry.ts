// What the tilted map draws in x-ray (app/ghost-layer.ts, docs/map-terrain.md): train stations and tunnels.
//
// A station is a few clean shapes: each station building as a glass volume (faint walls and roof, one crisp line
// round its top), each floor above or below the street as one glass plate with one outline (all of the floor's pieces
// merged into its shape), and where floors lie under ground, the ground over them as frosted glass (the veil), so
// they are seen through it. Made once per station from the data the 3D station view reads (StationSolid).
//
// A tunnel (a road, a railway, a path) is drawn inside the hill at its depth, between its two portals, with an arch
// at each portal and a strip of frosted ground over it.
//
// Pure geometry, no map and no WebGL: tested by tools/test_ghost_geometry.mts.

/** What a line or a face is: the layer gives each its own width, colour and strength. */
export const KIND = {
  /** Lines: a station building's outline. */
  shell: 0,
  /** Lines: a floor's outline. */
  floor: 1,
  /** Faces: a station building's walls. */
  wall: 2,
  /** Faces: its roof, a canopy. */
  roof: 3,
  /** Faces: a floor's plate. */
  plate: 4,
  /** Lines: tunnels of railways, roads and paths. */
  rail: 5,
  road: 6,
  path: 7,
  /** Lines: the arch over a tunnel's portal. */
  portal: 8,
} as const;
export type Kind = typeof KIND[keyof typeof KIND];
export const KINDS = 9;

/** What the layer draws of one thing. Each part first what lies under ground (drawn before the veil, so it is seen
 *  through it), then the rest. */
export interface GhostMesh {
  /** Seven numbers a line: ax, ay, az, bx, by, bz (metres) and its kind. The first `underLines` lie under ground. */
  lines: Float32Array;
  underLines: number;
  /** Triangles, four numbers a corner: x, y, z and the kind. The first `underFills` corners lie under ground. */
  fills: Float32Array;
  underFills: number;
  /** The frosted ground, triangles, four numbers a corner: x, y, z and its strength there (0–1). */
  veil: Float32Array;
}

/** Collects lines and faces, each under ground or over it, and the veil. */
export class MeshBuilder {
  private lineParts: number[][][] = [[], []]; // [under, over][order of the kind]
  private fillParts: number[][] = [[], []];
  readonly veil: number[] = [];
  /** `under`: whether it lies under ground; by default from its height (local metres, under −1.5 m). */
  line(a: readonly number[], b: readonly number[], kind: Kind, under = Math.min(a[2], b[2]) < UNDER) {
    if (a[0] === b[0] && a[1] === b[1] && a[2] === b[2]) return;
    const part = this.lineParts[under ? 0 : 1];
    const k = LINE_ORDER.indexOf(kind);
    (part[k] ||= []).push(a[0], a[1], a[2], b[0], b[1], b[2], kind);
  }
  ring(r: XY[], z: number, kind: Kind) {
    for (let i = 0; i < r.length; i++) this.line([r[i][0], r[i][1], z], [r[(i + 1) % r.length][0], r[(i + 1) % r.length][1], z], kind);
  }
  tri(a: readonly number[], b: readonly number[], c: readonly number[], kind: Kind, under = Math.max(a[2], b[2], c[2]) < UNDER) {
    this.fillParts[under ? 0 : 1].push(a[0], a[1], a[2], kind, b[0], b[1], b[2], kind, c[0], c[1], c[2], kind);
  }
  /** A flat polygon (counter-clockwise or not) at height z. */
  polygon(r: XY[], z: number, kind: Kind) {
    for (const [a, b, c] of triangulate(r)) this.tri([a[0], a[1], z], [b[0], b[1], z], [c[0], c[1], z], kind);
  }
  build(): GhostMesh {
    const under = this.lineParts[0].flat(2), over = this.lineParts[1].flat(2);
    return {
      lines: new Float32Array([...under, ...over]), underLines: under.length / 7,
      fills: new Float32Array([...this.fillParts[0], ...this.fillParts[1]]), underFills: this.fillParts[0].length / 4,
      veil: new Float32Array(this.veil),
    };
  }
}
/** The order lines are drawn in: a building's outline last, over the rest. */
const LINE_ORDER: Kind[] = [KIND.floor, KIND.path, KIND.road, KIND.rail, KIND.portal, KIND.shell];

/** Under this z (local metres) a station's part counts as under ground (a track bed lies 1.1 m under its floor). */
const UNDER = -1.5;
/** A floor's pieces closer than this (m) are one shape; outlines are simplified to SIMPLIFY (m). */
const MERGE = 1.5, SIMPLIFY = 0.8;
/** Floor shapes smaller than this (m²) are left out; so are buildings and canopies under MIN_BUILDING (kiosks and stair
 *  houses on the platforms). */
const MIN_FLOOR = 40, MIN_BUILDING = 60;
/** How far (m) the veil's edge fades out round what lies under it; its grid has at most VEIL_CELLS cells. */
const VEIL_SOFT = 8, VEIL_CELLS = 24000;
/** A face of a real roof mesh that faces up more than this is roof, else wall. */
const ROOF = 0.7;

// ---------------------------------------------------------------- stations

export interface StationGhostOptions {
  /** Every shell entry is the station's own (a rail layout's buildings and roofs). Else the shell is the
   *  surroundings too (a modelled station's neighbours): only what stands over the station's floors is kept. */
  ownShell?: boolean;
  /** The real roofs and walls (swissBUILDINGS3D) of a modelled station, when it has them. */
  meshes?: StationShellMesh[];
  /** The station's own floors at and above the street (its platforms and halls, not the squares round it), when the
   *  model says which. Else the slabs at and above the street. */
  floors?: XY[][];
}

/** A station's ghost, in its own metres (x east, y north from its origin, z over its level 0). */
export function stationGhost(solid: StationSolid, opts: StationGhostOptions = {}): GhostMesh {
  const b = new MeshBuilder();

  // Inside: each floor over or under the street as one shape (the street level is the map's own)
  const levels = new Map<number, { z: number; rings: XY[][] }>();
  for (const s of solid.slabs) {
    if (s.level === 0 || !s.rings[0] || s.rings[0].length < 3) continue;
    const l = levels.get(s.level) ?? { z: s.z, rings: [] };
    l.rings.push(s.rings[0]);
    levels.set(s.level, l);
  }
  for (const { z, rings } of levels.values()) {
    for (const { ring, hole } of floorShapes(rings)) {
      b.ring(ring, z, KIND.floor);
      if (!hole) b.polygon(ring, z, KIND.plate);
    }
  }

  // Outside: the station's buildings as glass volumes, canopies as glass roofs
  const floors = (opts.floors ?? solid.slabs.filter((s) => s.level >= 0 && s.z > -0.5).map((s) => s.rings[0])).filter((r) => r && r.length >= 3);
  const own = (r: XY[]) => Math.abs(area(r)) >= MIN_BUILDING && (opts.ownShell || overlap(r, floors) >= 0.5);
  for (const s of solid.shell) {
    if (s.ring.length < 3 || !own(s.ring)) continue;
    const r = simplifyRing(s.ring, SIMPLIFY);
    b.ring(r, s.top, KIND.shell);
    b.polygon(r, s.top, KIND.roof);
    if (s.kind === 'roof') continue; // a canopy: its roof is all there is to it
    if (s.base < UNDER || s.base > 0.5) b.ring(r, s.base, KIND.shell); // (at street level the map has it)
    for (let i = 0; i < r.length; i++) {
      const [p, q] = [r[i], r[(i + 1) % r.length]];
      b.tri([p[0], p[1], s.base], [q[0], q[1], s.base], [q[0], q[1], s.top], KIND.wall);
      b.tri([p[0], p[1], s.base], [q[0], q[1], s.top], [p[0], p[1], s.top], KIND.wall);
    }
  }
  for (const c of solid.av?.canopies ?? []) {
    if (!own(c.ring)) continue;
    const r = simplifyRing(c.ring, SIMPLIFY);
    b.ring(r, c.top, KIND.shell);
    b.polygon(r, c.top, KIND.roof);
  }
  for (const m of opts.meshes ?? []) realShell(m, b);

  // The ground over the floors under it turns to glass
  const below = solid.slabs.filter((s) => s.z < UNDER).map((s) => s.rings[0]).filter((r) => r && r.length >= 3);
  for (const v of veilGrid(below)) b.veil.push(v);
  return b.build();
}

/** A real roof or wall mesh: its faces as glass, and one clean line round its roof: its footprint traced on a grid
 *  (the mesh's own edges are facets and cracks), each point at the height of the roof there. */
function realShell(m: StationShellMesh, b: MeshBuilder) {
  const p = m.positions, idx = m.indices;
  const at = (i: number) => [p[i * 3], p[i * 3 + 1], p[i * 3 + 2]];
  const flatPts: XY[] = [];
  for (let i = 0; i < p.length; i += 3) flatPts.push([p[i], p[i + 1]]);
  const [x0, y0, x1, y1] = bounds(flatPts, 3);
  const cell = Math.max(0.75, Math.sqrt((x1 - x0) * (y1 - y0) / 60000));
  const nx = Math.ceil((x1 - x0) / cell), ny = Math.ceil((y1 - y0) / cell);
  const cover = new Float32Array(nx * ny), top = new Float32Array(nx * ny).fill(-Infinity);
  for (let t = 0; t + 2 < idx.length; t += 3) {
    const [A, B, C] = [at(idx[t]), at(idx[t + 1]), at(idx[t + 2])];
    const u = [B[0] - A[0], B[1] - A[1], B[2] - A[2]], w = [C[0] - A[0], C[1] - A[1], C[2] - A[2]];
    const nz = u[0] * w[1] - u[1] * w[0], len = Math.hypot(u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], nz);
    if (len < 1e-6) continue;
    b.tri(A, B, C, Math.abs(nz / len) > ROOF ? KIND.roof : KIND.wall);
    if (Math.abs(nz) < 1e-9) continue; // a wall seen from above is a line: the roofs next to it fill its cells
    // the cells whose middle the triangle covers, seen from above, and the roof's height there
    const i0 = Math.max(0, Math.floor((Math.min(A[0], B[0], C[0]) - x0) / cell)), i1 = Math.min(nx - 1, Math.ceil((Math.max(A[0], B[0], C[0]) - x0) / cell));
    const j0 = Math.max(0, Math.floor((Math.min(A[1], B[1], C[1]) - y0) / cell)), j1 = Math.min(ny - 1, Math.ceil((Math.max(A[1], B[1], C[1]) - y0) / cell));
    for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) {
      const x = x0 + (i + 0.5) * cell - A[0], y = y0 + (j + 0.5) * cell - A[1];
      const s1 = (x * w[1] - y * w[0]) / nz, s2 = (u[0] * y - u[1] * x) / nz;
      if (s1 < -1e-9 || s2 < -1e-9 || s1 + s2 > 1 + 1e-9) continue;
      const k = j * nx + i;
      cover[k] = 1;
      top[k] = Math.max(top[k], A[2] + s1 * u[2] + s2 * w[2]);
    }
  }
  // (one blur closes the cracks between faces)
  const grid = boxBlur(boxBlur(cover, nx, ny, 1, true), nx, ny, 1, false);
  const height = (pt: XY) => { // the roof's height at the covered cell nearest a point
    const ci = Math.round((pt[0] - x0) / cell - 0.5), cj = Math.round((pt[1] - y0) / cell - 0.5);
    let best = -Infinity, bestD = Infinity;
    for (let j = cj - 3; j <= cj + 3; j++) for (let i = ci - 3; i <= ci + 3; i++) {
      if (i < 0 || j < 0 || i >= nx || j >= ny || top[j * nx + i] === -Infinity) continue;
      const d = (i - ci) ** 2 + (j - cj) ** 2;
      if (d < bestD || (d === bestD && top[j * nx + i] > best)) { bestD = d; best = top[j * nx + i]; }
    }
    return best;
  };
  for (const r of contours(grid, nx, ny, 0.5)) {
    const ring = simplifyRing(r.map(([i, j]): XY => [x0 + (i + 0.5) * cell, y0 + (j + 0.5) * cell]), Math.max(SIMPLIFY, cell));
    if (ring.length < 3 || Math.abs(area(ring)) < MIN_BUILDING) continue;
    const zs = ring.map(height);
    for (let i = 0; i < ring.length; i++) {
      const k = (i + 1) % ring.length;
      if (zs[i] > 0.6 && zs[k] > 0.6) b.line([ring[i][0], ring[i][1], zs[i]], [ring[k][0], ring[k][1], zs[k]], KIND.shell);
    }
  }
}

/** A floor's pieces (slabs) as a few clean shapes: filled into a grid, pieces closer than MERGE joined, its outline
 *  traced (marching squares) and simplified. `hole`: a ring inside another (a well, a courtyard). */
export function floorShapes(rings: XY[][]): { ring: XY[]; hole: boolean }[] {
  const [x0, y0, x1, y1] = bounds(rings.flat(), MERGE * 3);
  const cell = Math.max(0.75, Math.sqrt((x1 - x0) * (y1 - y0) / 60000));
  const nx = Math.ceil((x1 - x0) / cell), ny = Math.ceil((y1 - y0) / cell);
  let grid = rasterize(rings, x0, y0, cell, nx, ny);
  const radius = Math.max(1, Math.round(MERGE / cell / 2));
  for (let pass = 0; pass < 2; pass++) grid = boxBlur(boxBlur(grid, nx, ny, radius, true), nx, ny, radius, false);
  const shapes = contours(grid, nx, ny, 0.5)
    .map((r) => simplifyRing(r.map(([i, j]): XY => [x0 + (i + 0.5) * cell, y0 + (j + 0.5) * cell]), Math.max(SIMPLIFY, cell)))
    .filter((r) => r.length >= 3 && Math.abs(area(r)) >= MIN_FLOOR);
  return shapes.map((ring) => ({ ring, hole: shapes.some((o) => o !== ring && Math.abs(area(o)) > Math.abs(area(ring)) && inRing(ring[0], o)) }));
}

/** The rings (in grid coordinates) where `g` crosses `level`; the grid's border must be below it. */
export function contours(g: Float32Array, nx: number, ny: number, level: number): XY[][] {
  const v = (i: number, j: number) => g[j * nx + i];
  // a crossing on the edge from node (i, j) to the next node along x (h) or y (v), keyed by the edge
  const point = new Map<string, XY>();
  const cross = (dir: 'h' | 'v', i: number, j: number): string => {
    const key = `${dir}${i},${j}`;
    if (!point.has(key)) {
      const a = v(i, j), b = dir === 'h' ? v(i + 1, j) : v(i, j + 1), t = (level - a) / (b - a);
      point.set(key, dir === 'h' ? [i + t, j] : [i, j + t]);
    }
    return key;
  };
  const segs: [string, string][] = [];
  for (let j = 0; j + 1 < ny; j++) for (let i = 0; i + 1 < nx; i++) {
    const c = (v(i, j) >= level ? 1 : 0) | (v(i + 1, j) >= level ? 2 : 0) | (v(i + 1, j + 1) >= level ? 4 : 0) | (v(i, j + 1) >= level ? 8 : 0);
    if (c === 0 || c === 15) continue;
    const B = () => cross('h', i, j), T = () => cross('h', i, j + 1), L = () => cross('v', i, j), R = () => cross('v', i + 1, j);
    switch (c) {
      case 1: case 14: segs.push([L(), B()]); break;
      case 2: case 13: segs.push([B(), R()]); break;
      case 3: case 12: segs.push([L(), R()]); break;
      case 4: case 11: segs.push([R(), T()]); break;
      case 6: case 9: segs.push([B(), T()]); break;
      case 7: case 8: segs.push([L(), T()]); break;
      case 5: segs.push([L(), T()], [B(), R()]); break;
      case 10: segs.push([L(), B()], [R(), T()]); break;
    }
  }
  // chain the segments into rings: every crossing has exactly two
  const at = new Map<string, number[]>();
  segs.forEach(([a, b], s) => { for (const k of [a, b]) { const l = at.get(k); if (l) l.push(s); else at.set(k, [s]); } });
  const used = new Uint8Array(segs.length), rings: XY[][] = [];
  for (let s0 = 0; s0 < segs.length; s0++) {
    if (used[s0]) continue;
    const ring: XY[] = [];
    let s = s0, from = segs[s0][0];
    while (!used[s]) {
      used[s] = 1;
      ring.push(point.get(from)!);
      const to = segs[s][0] === from ? segs[s][1] : segs[s][0];
      const next = at.get(to)!.find((x) => !used[x]);
      from = to;
      if (next == null) break;
      s = next;
    }
    if (ring.length >= 3) rings.push(ring);
  }
  return rings;
}

/** Fills rings into a grid of `cell` metres from (x0, y0): 1 inside any ring, row by row. */
function rasterize(rings: XY[][], x0: number, y0: number, cell: number, nx: number, ny: number): Float32Array {
  const grid = new Float32Array(nx * ny);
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
  return grid;
}

/** The glass over `rings` at z 0: full over them, fading out over VEIL_SOFT metres round them, as triangles (x, y, z,
 *  strength). Inside, whole runs of full cells along a row are one quad. */
export function veilGrid(rings: XY[][]): number[] {
  if (!rings.length) return [];
  const [x0, y0, x1, y1] = bounds(rings.flat(), VEIL_SOFT * 1.5);
  const cell = Math.max(1.5, Math.sqrt((x1 - x0) * (y1 - y0) / VEIL_CELLS));
  const nx = Math.ceil((x1 - x0) / cell), ny = Math.ceil((y1 - y0) / cell);
  let grid = rasterize(rings, x0, y0, cell, nx, ny);
  const radius = Math.max(1, Math.round(VEIL_SOFT / cell / 2));
  for (let pass = 0; pass < 3; pass++) grid = boxBlur(boxBlur(grid, nx, ny, radius, true), nx, ny, radius, false);
  const a = (i: number, j: number) => Math.min(1, grid[j * nx + i] * 2);
  const v: number[] = [];
  const quad = (i0: number, j: number, i1: number) => {
    const xa = x0 + (i0 + 0.5) * cell, xb = x0 + (i1 + 0.5) * cell, ya = y0 + (j + 0.5) * cell, yb = ya + cell;
    const [p, q, r, t] = [a(i0, j), a(i1, j), a(i1, j + 1), a(i0, j + 1)];
    v.push(xa, ya, 0, p, xb, ya, 0, q, xb, yb, 0, r, xa, ya, 0, p, xb, yb, 0, r, xa, yb, 0, t);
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
  return v;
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

// ---------------------------------------------------------------- tunnels

export interface Tunnel { line: XY[]; kind: Kind }
export interface TunnelOptions {
  /** The ground's height (m) at a point, as the map draws it; null where it is not known. */
  ground: (p: XY) => number | null;
  /** Whether an end of a tunnel is a portal to show (not where the map's data stops). */
  portalAt?: (p: XY) => boolean;
}
/** Pieces of tunnel closer than this (m) at an end are one tunnel (the map's tiles cut them). */
const JOIN = 3;
/** The longest step (m) between points where the ground is looked at. */
const STEP = 25;
/** How deep (m) a tunnel lies under the ground at least, past its portals; it gets there at 1:4. */
const COVER = 10;
/** The frosted strip over a tunnel: its half-width (m) and strength. */
const STRIP = 14, STRIP_STRENGTH = 0.75;
/** A tunnel shorter than this (m: an underpass under a road) gets no arches. */
const MIN_ARCHED = 40;
/** The portal's arch, its radius (m) per kind. */
const ARCH: Partial<Record<Kind, number>> = { [KIND.rail]: 4.5, [KIND.road]: 5, [KIND.path]: 2.2 };

/** Tunnels in metres from an anchor (x east, y north), z in metres above sea level as the map draws the ground. Each
 *  runs from portal to portal, straight between their heights, but always some way under the ground. The arches over
 *  the portals are a mesh of their own (`portals`): they show only from closer. */
export function tunnelGhost(tunnels: Tunnel[], opts: TunnelOptions): { tunnels: GhostMesh; portals: GhostMesh } {
  const b = new MeshBuilder(), arches = new MeshBuilder();
  const pieces = tunnels.map((t) => ({ kind: t.kind, line: densify(t.line, STEP) })).filter((t) => t.line.length >= 2);
  // which pieces are one tunnel: an end of one on (or at) another
  const near = new SegmentIndex(pieces.map((p) => p.line));
  const parent = pieces.map((_, i) => i);
  const root = (i: number): number => (parent[i] === i ? i : (parent[i] = root(parent[i])));
  const free: { piece: number; end: XY; inward: XY }[] = [];
  pieces.forEach((p, i) => {
    for (const [end, inward] of [[p.line[0], p.line[1]], [p.line[p.line.length - 1], p.line[p.line.length - 2]]] as [XY, XY][]) {
      const other = near.closest(end, JOIN, i);
      if (other < 0) free.push({ piece: i, end, inward });
      else parent[root(i)] = root(other);
    }
  });
  const length = new Map<number, number>();
  pieces.forEach((p, i) => {
    let l = 0;
    for (let k = 1; k < p.line.length; k++) l += Math.hypot(p.line[k][0] - p.line[k - 1][0], p.line[k][1] - p.line[k - 1][1]);
    length.set(root(i), (length.get(root(i)) ?? 0) + l);
  });
  const portals = new Map<number, { end: XY; z: number }[]>();
  for (const f of free) {
    const z = opts.ground(f.end);
    if (z == null) continue;
    const list = portals.get(root(f.piece)) ?? [];
    list.push({ end: f.end, z });
    portals.set(root(f.piece), list);
    const r = ARCH[pieces[f.piece].kind];
    if (r && length.get(root(f.piece))! >= MIN_ARCHED && (!opts.portalAt || opts.portalAt(f.end))) arch(arches, f.end, f.inward, z, r);
  }
  for (let i = 0; i < pieces.length; i++) {
    const { line, kind } = pieces[i], ends = portals.get(root(i)) ?? [];
    const pts = line.map((p) => {
      const ground = opts.ground(p);
      if (ground == null) return null;
      // between the portals' heights, weighted by how near each is; and some way under the ground
      let w = 0, sum = 0, nearest = Infinity;
      for (const e of ends) {
        const raw = Math.hypot(p[0] - e.end[0], p[1] - e.end[1]), d = Math.max(1, raw);
        w += 1 / d; sum += e.z / d; nearest = Math.min(nearest, raw);
      }
      const cover = Math.min(COVER, nearest / 4);
      return [p[0], p[1], Math.min(w ? sum / w : ground - COVER, ground - cover), ground];
    });
    for (let k = 1; k < pts.length; k++) {
      const a = pts[k - 1], c = pts[k];
      if (!a || !c) continue;
      b.line(a, c, kind, true);
      strip(b, a, c);
    }
  }
  return { tunnels: b.build(), portals: arches.build() };
}

/** The arch over a portal: half a circle across the tunnel's way, standing on the ground, and its sill. */
function arch(b: MeshBuilder, end: XY, inward: XY, z: number, r: number) {
  const dx = inward[0] - end[0], dy = inward[1] - end[1], len = Math.hypot(dx, dy) || 1;
  const nx = -dy / len, ny = dx / len; // across the way
  const N = 10;
  let prev: number[] | null = null;
  for (let k = 0; k <= N; k++) {
    const t = Math.PI * k / N;
    const p = [end[0] + nx * r * Math.cos(t), end[1] + ny * r * Math.cos(t), z + r * Math.sin(t)];
    if (prev) b.line(prev, p, KIND.portal, false);
    prev = p;
  }
  b.line([end[0] + nx * r, end[1] + ny * r, z], [end[0] - nx * r, end[1] - ny * r, z], KIND.portal, false);
}

/** The frosted ground over a tunnel's step from a to c (x, y, z, ground): strong over it, fading out to its sides. */
function strip(b: MeshBuilder, a: number[], c: number[]) {
  const dx = c[0] - a[0], dy = c[1] - a[1], len = Math.hypot(dx, dy) || 1;
  const nx = -dy / len * STRIP, ny = dx / len * STRIP;
  const S = STRIP_STRENGTH, lift = 0.5;
  for (const side of [1, -1]) {
    const pa = [a[0] + nx * side, a[1] + ny * side, a[3] + lift, 0], pc = [c[0] + nx * side, c[1] + ny * side, c[3] + lift, 0];
    const ma = [a[0], a[1], a[3] + lift, S], mc = [c[0], c[1], c[3] + lift, S];
    b.veil.push(...ma, ...mc, ...pc, ...ma, ...pc, ...pa);
  }
}

/** Finds the line nearest a point among many (a grid of their segments' boxes). */
class SegmentIndex {
  private cells = new Map<string, [number, number][]>();
  private lines: XY[][];
  private size: number;
  constructor(lines: XY[][], size = 50) {
    this.lines = lines;
    this.size = size;
    lines.forEach((l, li) => {
      for (let s = 1; s < l.length; s++) {
        const [x0, x1] = [Math.min(l[s - 1][0], l[s][0]), Math.max(l[s - 1][0], l[s][0])];
        const [y0, y1] = [Math.min(l[s - 1][1], l[s][1]), Math.max(l[s - 1][1], l[s][1])];
        for (let i = Math.floor(x0 / size); i <= Math.floor(x1 / size); i++) for (let j = Math.floor(y0 / size); j <= Math.floor(y1 / size); j++) {
          const k = i + ',' + j;
          const c = this.cells.get(k);
          if (c) c.push([li, s]); else this.cells.set(k, [[li, s]]);
        }
      }
    });
  }
  /** The line (not `skip`) that passes within `within` metres of p, or −1. */
  closest(p: XY, within: number, skip: number): number {
    let best = -1, bestD = within;
    for (let i = Math.floor((p[0] - within) / this.size); i <= Math.floor((p[0] + within) / this.size); i++) {
      for (let j = Math.floor((p[1] - within) / this.size); j <= Math.floor((p[1] + within) / this.size); j++) {
        for (const [li, s] of this.cells.get(i + ',' + j) ?? []) {
          if (li === skip) continue;
          const d = distToSegment(p, this.lines[li][s - 1], this.lines[li][s]);
          if (d <= bestD) { bestD = d; best = li; }
        }
      }
    }
    return best;
  }
}

function distToSegment([px, py]: XY, [ax, ay]: XY, [bx, by]: XY): number {
  const dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
  const t = l2 ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / l2)) : 0;
  return Math.hypot(px - ax - t * dx, py - ay - t * dy);
}

/** The line with points added so that no step is longer than `step`. */
export function densify(l: XY[], step: number): XY[] {
  const out: XY[] = [];
  for (let i = 0; i < l.length; i++) {
    if (i) {
      const [ax, ay] = l[i - 1], [bx, by] = l[i], n = Math.ceil(Math.hypot(bx - ax, by - ay) / step);
      for (let k = 1; k < n; k++) out.push([ax + (bx - ax) * k / n, ay + (by - ay) * k / n]);
    }
    out.push(l[i]);
  }
  return out;
}

// ---------------------------------------------------------------- helpers

/** How much of ring `r` lies over any of `floors` (0–1), from a grid of points in it. */
export function overlap(r: XY[], floors: XY[][]): number {
  const [minX, minY, maxX, maxY] = bounds(r, 0);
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

/** Ear clipping of a simple polygon (either winding): its triangles. */
export function triangulate(ring: XY[]): [XY, XY, XY][] {
  const pts = area(ring) < 0 ? [...ring].reverse() : [...ring]; // (area() is positive counter-clockwise)
  const out: [XY, XY, XY][] = [];
  const cross = (a: XY, b: XY, c: XY) => (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
  const inside = (p: XY, a: XY, b: XY, c: XY) => cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0;
  let guard = pts.length * pts.length;
  while (pts.length > 3 && guard-- > 0) {
    let cut = false;
    for (let i = 0; i < pts.length; i++) {
      const a = pts[(i + pts.length - 1) % pts.length], b = pts[i], c = pts[(i + 1) % pts.length];
      if (cross(a, b, c) <= 0) continue; // a reflex corner
      if (pts.some((p) => p !== a && p !== b && p !== c && inside(p, a, b, c))) continue;
      out.push([a, b, c]);
      pts.splice(i, 1);
      cut = true;
      break;
    }
    if (!cut) break; // not simple after all: the rest as a fan
  }
  for (let i = 1; i + 1 < pts.length; i++) out.push([pts[0], pts[i], pts[i + 1]]);
  return out;
}

function bounds(points: XY[], pad: number): [number, number, number, number] {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const [x, y] of points) { minX = Math.min(minX, x); minY = Math.min(minY, y); maxX = Math.max(maxX, x); maxY = Math.max(maxY, y); }
  return [minX - pad, minY - pad, maxX + pad, maxY + pad];
}

function inRing([x, y]: XY, r: XY[]): boolean {
  let c = false;
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) {
    const [xi, yi] = r[i], [xj, yj] = r[j];
    if ((yi > y) !== (yj > y) && x < (xj - xi) * (y - yi) / (yj - yi) + xi) c = !c;
  }
  return c;
}

/** Signed area: positive counter-clockwise. */
function area(r: XY[]): number {
  let s = 0;
  for (let i = 0, j = r.length - 1; i < r.length; j = i++) s += (r[j][0] - r[i][0]) * (r[j][1] + r[i][1]);
  return s / 2;
}

/** Douglas–Peucker. */
export function simplifyLine(l: XY[], tol: number): XY[] {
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
function simplifyRing(r: XY[], tol: number): XY[] {
  if (r.length < 5) return r;
  // split at the point farthest from the first, so both halves have fixed ends
  let far = 0, d = -1;
  for (let i = 1; i < r.length; i++) { const e = Math.hypot(r[i][0] - r[0][0], r[i][1] - r[0][1]); if (e > d) { d = e; far = i; } }
  const a = simplifyLine(r.slice(0, far + 1), tol), b = simplifyLine([...r.slice(far), r[0]], tol);
  const s = [...a, ...b.slice(1, -1)];
  return s.length >= 3 ? s : r;
}
