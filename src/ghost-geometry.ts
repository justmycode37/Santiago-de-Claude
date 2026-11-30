// What the tilted map draws of train stations (app/ghost-layer.ts, docs/map-terrain.md), and where road tunnels
// begin and end (app/tunnel-icons.ts).
//
// A station's outside comes first: each station building as a glass volume, its faces lit by where they face, with a
// crisp line round its top and its foot, its corners, and the ridges of a real roof. Inside, quieter: each floor above
// or below the street as one glass plate with one outline (the floor's pieces merged into its shape), and where floors
// lie under ground, the ground over them as frosted glass (the veil), so they are seen through it. Made once per
// station from the data the 3D station view reads (StationSolid).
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
  /** Lines: a station building's corners and roof ridges, finer than its outline. */
  ridge: 5,
  /** Lines: the floor plan inside: rooms (shops, waiting rooms) and walls. */
  room: 6,
  /** Lines: what joins the floors: stairs, escalators, ramps, lifts. */
  link: 7,
  /** Lines: the columns that carry a hall or a deck (the cadastral survey's pillars). */
  column: 8,
  /** Lines: the journey's walk where it leaves the street, at its floor's height: up (a footbridge, a deck) … */
  walk: 9,
  /** … and under ground: drawn over everything too (it is the way to go), in a deeper colour. */
  walkUnder: 10,
  /** Lines: the arrows on the walk, the way it goes, as on the flat map. */
  walkArrow: 11,
  /** Lines: the walk's dark edge, as on the flat map. */
  walkCasing: 12,
  /** Lines: the steps drawn across the walk where it goes up or down a stair. */
  walkTread: 13,
} as const;
export type Kind = typeof KIND[keyof typeof KIND];
export const KINDS = 14;

/** What the layer draws of one thing. Each part first what lies under ground (drawn before the veil, so it is seen
 *  through it), then the rest. */
export interface GhostMesh {
  /** Thirteen numbers a line: the point before it, its two ends, the point after it (x, y, z each, metres) and its
   *  kind. The points before and after (the line's own end where it has no neighbour) let the layer join the lines of
   *  a path without a seam. The first `underLines` lie under ground. */
  lines: Float32Array;
  underLines: number;
  /** Triangles, five numbers a corner: x, y, z, the kind and how much light the face catches (0–1). The first
   *  `underFills` corners lie under ground. */
  fills: Float32Array;
  underFills: number;
  /** The frosted ground, triangles, four numbers a corner: x, y, z and its strength there (0–1). */
  veil: Float32Array;
  /** Where each kind's lines begin, in LINE_ORDER, within the lines under ground (the first LINE_ORDER.length) and
   *  within those over it (the rest): a kind that does not show is skipped by drawing from the next one on. */
  lineStarts: number[];
  /** The box round all of it (local metres): x0, y0, z0, x1, y1, z1; a thing off the screen is not drawn. */
  box: number[];
}

/** Collects lines and faces, each under ground or over it, and the veil. */
export class MeshBuilder {
  private lineParts: number[][][] = [[], []]; // [under, over][order of the kind]
  private fillParts: number[][] = [[], []];
  readonly veil: number[] = [];
  /** One continuous line through `pts` (x, y, z), closed back to its start or not. Each piece lies under ground or
   *  not by its own height (local metres, under −1.5 m), unless `under` says for each piece. */
  path(pts: readonly (readonly number[])[], closed: boolean, kind: Kind, under?: (i: number) => boolean) {
    const n = pts.length, k = LINE_ORDER.indexOf(kind);
    for (let i = 0; i < (closed ? n : n - 1); i++) {
      const a = pts[i], b = pts[(i + 1) % n];
      if (a[0] === b[0] && a[1] === b[1] && a[2] === b[2]) continue;
      const prev = closed || i > 0 ? pts[(i + n - 1) % n] : a, next = closed || i + 2 < n ? pts[(i + 2) % n] : b;
      const part = this.lineParts[(under ? under(i) : Math.min(a[2], b[2]) < UNDER) ? 0 : 1];
      (part[k] ||= []).push(prev[0], prev[1], prev[2], a[0], a[1], a[2], b[0], b[1], b[2], next[0], next[1], next[2], kind);
    }
  }
  line(a: readonly number[], b: readonly number[], kind: Kind) {
    this.path([a, b], false, kind);
  }
  ring(r: XY[], z: number, kind: Kind) {
    this.path(r.map(([x, y]) => [x, y, z]), true, kind);
  }
  tri(a: readonly number[], b: readonly number[], c: readonly number[], kind: Kind, under = Math.max(a[2], b[2], c[2]) < UNDER) {
    // lit from the north-west and above, either side alike (glass): a building's sides read as its shape
    const u = [b[0] - a[0], b[1] - a[1], b[2] - a[2]], w = [c[0] - a[0], c[1] - a[1], c[2] - a[2]];
    const n = [u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], u[0] * w[1] - u[1] * w[0]];
    const len = Math.hypot(n[0], n[1], n[2]) || 1;
    const light = Math.abs(n[0] * LIGHT[0] + n[1] * LIGHT[1] + n[2] * LIGHT[2]) / len;
    this.fillParts[under ? 0 : 1].push(a[0], a[1], a[2], kind, light, b[0], b[1], b[2], kind, light, c[0], c[1], c[2], kind, light);
  }
  /** A flat polygon (counter-clockwise or not) at height z. */
  polygon(r: XY[], z: number, kind: Kind) {
    for (const [a, b, c] of triangulate(r)) this.tri([a[0], a[1], z], [b[0], b[1], z], [c[0], c[1], z], kind);
  }
  build(): GhostMesh {
    const lineStarts: number[] = [];
    for (const part of this.lineParts) {
      let n = 0;
      for (let k = 0; k < LINE_ORDER.length; k++) { lineStarts.push(n); n += (part[k]?.length ?? 0) / 13; }
    }
    const under = this.lineParts[0].flat(2), over = this.lineParts[1].flat(2);
    const lines = new Float32Array(under.length + over.length);
    lines.set(under); lines.set(over, under.length);
    const fills = new Float32Array(this.fillParts[0].length + this.fillParts[1].length);
    fills.set(this.fillParts[0]); fills.set(this.fillParts[1], this.fillParts[0].length);
    const box = [Infinity, Infinity, Infinity, -Infinity, -Infinity, -Infinity];
    const grow = (a: Float32Array, stride: number, offsets: number[]) => {
      for (let i = 0; i < a.length; i += stride) for (const o of offsets) for (let c = 0; c < 3; c++) {
        const v = a[i + o + c];
        if (v < box[c]) box[c] = v;
        if (v > box[c + 3]) box[c + 3] = v;
      }
    };
    grow(lines, 13, [3, 6]);
    grow(fills, 5, [0]);
    return { lines, underLines: under.length / 13, fills, underFills: this.fillParts[0].length / 5, veil: new Float32Array(this.veil), lineStarts, box };
  }
}
/** The order lines are drawn in: a building's outline over the rest, the walk over all. Also the order the kinds fade
 *  in as the map tilts, last first (ghost-layer.ts draws from the first kind that shows on). */
export const LINE_ORDER: Kind[] = [KIND.column, KIND.room, KIND.link, KIND.floor, KIND.ridge, KIND.shell, KIND.walkCasing, KIND.walkUnder, KIND.walk, KIND.walkTread, KIND.walkArrow];
/** Where the light comes from (a unit vector: north-north-west, 50 degrees up; not quite diagonal, so that the walls
 *  of a rectangular building each catch their own light). */
const LIGHT = [-0.3, 0.55, 0.78];

/** Under this z (local metres) a station's part counts as under ground (a track bed lies 1.1 m under its floor). */
const UNDER = -1.5;
/** A floor's pieces closer than this (m) are one shape; outlines are simplified to SIMPLIFY (m), traced ones (from a
 *  grid) to at least TRACED (m) or their cell, before they are smoothed. */
const MERGE = 1.5, SIMPLIFY = 0.8, TRACED = 1.2;
/** An outline keeps a sharp corner where it turns more than this; elsewhere it is drawn as a smooth curve. */
const SHARP = 50 * Math.PI / 180;
/** Floor shapes smaller than this (m²) are left out; so are buildings and canopies under MIN_BUILDING (kiosks and stair
 *  houses on the platforms), and rooms under MIN_ROOM. */
const MIN_FLOOR = 40, MIN_BUILDING = 60, MIN_ROOM = 15;
/** A column without a known top stands this high (m) over its floor. */
const COLUMN = 4.5;
/** How far (m) the veil's edge fades out round what lies under it; its grid has at most VEIL_CELLS cells. */
const VEIL_SOFT = 8, VEIL_CELLS = 24000;
/** A face of a real roof mesh that faces up more than this is roof, else wall. */
const ROOF = 0.7;
/** A building's corner is drawn where its outline turns more than CORNER, at most MAX_CORNERS of them. */
const CORNER = 30 * Math.PI / 180, MAX_CORNERS = 14;
/** A real roof's edges: faces facing up more than SLOPED are roof; two faces that fold less than FOLD are one
 *  surface (a curved roof's facets); edges shorter than MIN_EDGE (m), fine ones shorter than MIN_FINE, are noise; corners
 *  closer than WELD (m) are one. */
/** Two parallel edges of a real roof closer than this (m) are one (the top and underside of a roof slab). */
const TWIN = 0.5;
/** How far (m) past an open edge the surface is looked for. */
const PROBE = 0.15;
const SLOPED = 0.3, FOLD = Math.cos(20 * Math.PI / 180), MIN_EDGE = 0.3, MIN_FINE = 1, WELD = 0.05;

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

/** A station's ghost, in its own metres (x east, y north from its origin, z over its level 0), and what it covers:
 *  `floors`, its own floors at and above the street, and `outside`, the footprints of the buildings drawn (for
 *  stationExtras, which adds those of the base map). */
export function stationGhost(solid: StationSolid, opts: StationGhostOptions = {}): { mesh: GhostMesh; floors: XY[][]; outside: XY[][] } {
  const b = new MeshBuilder();
  const outside: XY[][] = [];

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

  // Inside, finer and quieter: the floor plan (rooms, walls), what joins the floors, the columns of the halls
  const levelZ = new Map(solid.levels.map((l) => [l.id, l.z]));
  for (const r of solid.rooms) if (r.ring.length >= 3 && Math.abs(area(r.ring)) >= MIN_ROOM) b.ring(outline(r.ring), r.z, KIND.room);
  for (const w of solid.walls) if (w.kind === 'wall' && w.line.length >= 2) b.path(simplifyLine(w.line, SIMPLIFY).map(([x, y]) => [x, y, w.z]), false, KIND.room);
  for (const w of solid.av?.walls ?? []) {
    const z = levelZ.get(w.level);
    if (z != null && w.line.length >= 2) b.path(simplifyLine(w.line, SIMPLIFY).map(([x, y]) => [x, y, z]), false, KIND.room);
  }
  for (const c of solid.connectors) {
    if (c.kind === 'elevator') { if (c.zs.length > 1) b.line([c.xy[0], c.xy[1], Math.min(...c.zs)], [c.xy[0], c.xy[1], Math.max(...c.zs)], KIND.link); }
    else if (c.pts.length >= 2 && c.pts.some((q) => Math.abs(q[2]) > 0.5)) b.path(c.pts, false, KIND.link);
  }
  for (const p of solid.av?.pillars ?? []) {
    const z = levelZ.get(p.level);
    if (z == null || p.ring.length < 3) continue;
    let cx = 0, cy = 0;
    for (const [x, y] of p.ring) { cx += x; cy += y; }
    cx /= p.ring.length; cy /= p.ring.length;
    b.line([cx, cy, z], [cx, cy, p.top ?? z + COLUMN], KIND.column);
  }

  // Outside: the real roofs first (where the data has them), then the station's other buildings as glass volumes
  // (not where a real roof already stands), canopies as glass roofs
  const floors = (opts.floors ?? solid.slabs.filter((s) => s.level >= 0 && s.z > -0.5).map((s) => s.rings[0])).filter((r) => r && r.length >= 3);
  for (const m of opts.meshes ?? []) if (meshOverlap(m, outside) < 0.5) outside.push(...realShell(m, b));
  const own = (r: XY[]) => Math.abs(area(r)) >= MIN_BUILDING && (opts.ownShell || overlap(r, floors) >= 0.5) && overlap(r, outside) < 0.5;
  for (const s of solid.shell) {
    if (s.ring.length < 3 || !own(s.ring)) continue;
    volume(b, outline(s.ring), s.base, s.top, s.kind === 'roof');
    outside.push(s.ring);
  }
  for (const c of solid.av?.canopies ?? []) {
    if (!own(c.ring)) continue;
    volume(b, outline(c.ring), c.top, c.top, true);
    outside.push(c.ring);
  }

  // The ground over the floors under it turns to glass
  const below = solid.slabs.filter((s) => s.z < UNDER).map((s) => s.rings[0]).filter((r) => r && r.length >= 3);
  for (const v of veilGrid(below)) b.veil.push(v);
  return { mesh: b.build(), floors, outside };
}

/** A building as a glass volume: lit walls, its roof, a crisp line round its top and its foot, its sharpest corners.
 *  A canopy: its roof and the line round it (its posts would only be noise). */
function volume(b: MeshBuilder, r: XY[], base: number, top: number, canopy: boolean) {
  b.ring(r, top, KIND.shell);
  b.polygon(r, top, KIND.roof);
  if (canopy) return;
  b.ring(r, base, KIND.shell);
  for (let i = 0; i < r.length; i++) {
    const [p, q] = [r[i], r[(i + 1) % r.length]];
    b.tri([p[0], p[1], base], [q[0], q[1], base], [q[0], q[1], top], KIND.wall);
    b.tri([p[0], p[1], base], [q[0], q[1], top], [p[0], p[1], top], KIND.wall);
  }
  for (const p of corners(r)) b.line([p[0], p[1], base], [p[0], p[1], top], KIND.ridge);
}

/** A building of the base map (swisstopo's `building`, with its heights), in a station's metres. */
export interface MapBuilding { ring: XY[]; base: number; top: number; roof: boolean }
/** The base map's buildings that stand over a station's own floors (its halls, its platform roofs), where the station's
 *  data has none (`outside`): as glass volumes like its own. The map's tiles cut buildings into pieces: those of the
 *  same height and kind are merged into one shape first. */
export function stationExtras(buildings: MapBuilding[], floors: XY[][], outside: XY[][]): GhostMesh {
  const b = new MeshBuilder();
  const groups = new Map<string, { base: number; top: number; roof: boolean; rings: XY[][] }>();
  for (const m of buildings) {
    if (m.ring.length < 3 || m.top - m.base < 2 || overlap(m.ring, floors) < 0.3) continue;
    const key = `${Math.round(m.base)}/${Math.round(m.top)}/${m.roof}`;
    const g = groups.get(key) ?? { base: m.base, top: m.top, roof: m.roof, rings: [] };
    g.rings.push(m.ring);
    groups.set(key, g);
  }
  for (const g of groups.values()) {
    for (const { ring, hole } of floorShapes(g.rings)) {
      if (hole || Math.abs(area(ring)) < MIN_BUILDING || overlap(ring, outside) >= 0.5 || overlap(ring, floors) < 0.4) continue;
      // a roof over the platforms: its top only (a canopy); else the whole building, standing on the street
      volume(b, ring, g.roof ? g.top : Math.max(0, g.base), g.top, g.roof);
    }
  }
  return b.build();
}

/** How much of a mesh (the share of its corners, seen from above) lies inside `rings`. */
function meshOverlap(m: StationShellMesh, rings: XY[][]): number {
  if (!rings.length) return 0;
  const p = m.positions, n = p.length / 3, step = Math.max(1, Math.floor(n / 100));
  let k = 0, inside = 0;
  for (let i = 0; i < n; i += step, k++) if (rings.some((r) => inRing([p[i * 3], p[i * 3 + 1]], r))) inside++;
  return k ? inside / k : 0;
}

/** A real roof or wall mesh, drawn as the building is designed: its faces as glass, and every edge that shapes it,
 *  as the mesh has them: eaves and gables (where a roof meets a wall, or ends) strong; ridges, hips, valleys, dormers
 *  and the corners of the walls finer. A mesh's own pieces are not all joined (swissBUILDINGS3D's are not watertight):
 *  an open edge is drawn unless it lies in the plane of a face next to it (a seam in the middle of a flat roof or wall),
 *  and a fold gentler than FOLD (the facets of a curved roof) is not an edge. Its foot is the map's. Returns its
 *  footprint (traced on a grid, so that other sources' buildings under it are left out). */
function realShell(m: StationShellMesh, b: MeshBuilder): XY[][] {
  const p = m.positions, idx = m.indices;
  const at = (i: number) => [p[i * 3], p[i * 3 + 1], p[i * 3 + 2]];
  // corners that are the same point (to WELD) are one
  const ids = new Map<string, number>(), first: number[] = [];
  const id = (i: number) => {
    const k = Math.round(p[i * 3] / WELD) + ',' + Math.round(p[i * 3 + 1] / WELD) + ',' + Math.round(p[i * 3 + 2] / WELD);
    let v = ids.get(k);
    if (v == null) { v = first.length; ids.set(k, v); first.push(i); }
    return v;
  };
  const edges = new Map<string, { a: number; b: number; normals: number[][]; third: number[] }>();
  const tris: { A: number[]; B: number[]; C: number[]; n: number[] }[] = [];
  const faces = new Set<string>();
  const flatPts: XY[] = [];
  for (let i = 0; i < p.length; i += 3) flatPts.push([p[i], p[i + 1]]);
  const [x0, y0, x1, y1] = bounds(flatPts, 3);
  const cell = Math.max(0.75, Math.sqrt((x1 - x0) * (y1 - y0) / 60000));
  const nx = Math.ceil((x1 - x0) / cell), ny = Math.ceil((y1 - y0) / cell);
  const cover = new Float32Array(nx * ny);
  for (let t = 0; t + 2 < idx.length; t += 3) {
    const [A, B, C] = [at(idx[t]), at(idx[t + 1]), at(idx[t + 2])];
    const u = [B[0] - A[0], B[1] - A[1], B[2] - A[2]], w = [C[0] - A[0], C[1] - A[1], C[2] - A[2]];
    const n = [u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], u[0] * w[1] - u[1] * w[0]];
    const len = Math.hypot(n[0], n[1], n[2]);
    if (len < 1e-6) continue;
    const normal = n.map((x) => x / len);
    const c = [idx[t], idx[t + 1], idx[t + 2]].map(id), corner = [A, B, C];
    // the data gives most faces twice, once for each side: glass is the same from both, so each is drawn once
    const face = [...c].sort((x, y) => x - y).join(',');
    if (!faces.has(face)) { faces.add(face); b.tri(A, B, C, Math.abs(normal[2]) > ROOF ? KIND.roof : KIND.wall); }
    tris.push({ A, B, C, n: normal });
    for (let e = 0; e < 3; e++) {
      const x = Math.min(c[e], c[(e + 1) % 3]), y = Math.max(c[e], c[(e + 1) % 3]);
      if (x === y) continue;
      const edge = edges.get(x + ':' + y);
      // (a face given twice, once for each side, counts once)
      if (!edge) edges.set(x + ':' + y, { a: x, b: y, normals: [normal], third: corner[(e + 2) % 3] });
      else if (!edge.normals.some((m) => Math.abs(m[0] * normal[0] + m[1] * normal[1] + m[2] * normal[2]) > 0.9999)) edge.normals.push(normal);
    }
    // its footprint: the cells whose middle the triangle covers, seen from above
    if (Math.abs(n[2]) < 1e-9) continue;
    const i0 = Math.max(0, Math.floor((Math.min(A[0], B[0], C[0]) - x0) / cell)), i1 = Math.min(nx - 1, Math.ceil((Math.max(A[0], B[0], C[0]) - x0) / cell));
    const j0 = Math.max(0, Math.floor((Math.min(A[1], B[1], C[1]) - y0) / cell)), j1 = Math.min(ny - 1, Math.ceil((Math.max(A[1], B[1], C[1]) - y0) / cell));
    for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) {
      const x = x0 + (i + 0.5) * cell - A[0], y = y0 + (j + 0.5) * cell - A[1];
      const s1 = (x * w[1] - y * w[0]) / n[2], s2 = (u[0] * y - u[1] * x) / n[2];
      if (s1 >= -1e-9 && s2 >= -1e-9 && s1 + s2 <= 1 + 1e-9) cover[j * nx + i] = 1;
    }
  }
  // An open edge: the triangles by where they are, to look just past it (away from its own face, in its plane) for
  // the surface going on: in the same plane it is a seam (not an edge); turning, a crease; nothing there, a border.
  const cells = new Map<string, number[]>();
  tris.forEach((t, i) => {
    for (let x = Math.floor(Math.min(t.A[0], t.B[0], t.C[0]) / 4); x <= Math.floor(Math.max(t.A[0], t.B[0], t.C[0]) / 4); x++) {
      for (let y = Math.floor(Math.min(t.A[1], t.B[1], t.C[1]) / 4); y <= Math.floor(Math.max(t.A[1], t.B[1], t.C[1]) / 4); y++) {
        const k = x + ',' + y, list = cells.get(k);
        if (list) list.push(i); else cells.set(k, [i]);
      }
    }
  });
  const seam = (e: { a: number; b: number; normals: number[][]; third: number[] }) => {
    const pa = at(first[e.a]), pb = at(first[e.b]), n = e.normals[0];
    const d = [pb[0] - pa[0], pb[1] - pa[1], pb[2] - pa[2]];
    let out = [n[1] * d[2] - n[2] * d[1], n[2] * d[0] - n[0] * d[2], n[0] * d[1] - n[1] * d[0]]; // in the plane, across the edge
    const ol = Math.hypot(out[0], out[1], out[2]) || 1;
    out = out.map((v) => v / ol);
    const mid = [(pa[0] + pb[0]) / 2, (pa[1] + pb[1]) / 2, (pa[2] + pb[2]) / 2];
    if ((e.third[0] - mid[0]) * out[0] + (e.third[1] - mid[1]) * out[1] + (e.third[2] - mid[2]) * out[2] > 0) out = out.map((v) => -v);
    // probe at a quarter and three quarters along it too: a long border may be met by several pieces
    for (const f of [0.25, 0.5, 0.75]) {
      const q = [pa[0] + d[0] * f + out[0] * PROBE, pa[1] + d[1] * f + out[1] * PROBE, pa[2] + d[2] * f + out[2] * PROBE];
      for (const i of cells.get(Math.floor(q[0] / 4) + ',' + Math.floor(q[1] / 4)) ?? []) {
        const t = tris[i];
        if (Math.abs(t.n[0] * n[0] + t.n[1] * n[1] + t.n[2] * n[2]) < FOLD) continue;
        if (onTriangle(q, t.A, t.B, t.C, t.n)) return true;
      }
    }
    return false;
  };
  const strong: number[][][] = [], fine: number[][][] = [];
  for (const e of edges.values()) {
    const pa = at(first[e.a]), pb = at(first[e.b]);
    if (Math.hypot(pa[0] - pb[0], pa[1] - pb[1], pa[2] - pb[2]) < MIN_EDGE) continue;
    if (Math.abs(pa[2]) < 0.6 && Math.abs(pb[2]) < 0.6) continue; // its foot: the map has it
    const up = e.normals.map((n) => Math.abs(n[2]) > SLOPED);
    if (e.normals.length === 2) {
      const [n1, n2] = e.normals;
      if (Math.abs(n1[0] * n2[0] + n1[1] * n2[1] + n1[2] * n2[2]) >= FOLD) continue; // the same surface
      (up[0] !== up[1] ? strong : fine).push([pa, pb]); // a roof meeting a wall: an eave; else a ridge, hip, valley, corner
    } else if (e.normals.length === 1) {
      if (seam(e)) continue;
      (up[0] ? strong : fine).push([pa, pb]); // a roof's open edge is its eave or verge
    } else strong.push([pa, pb]);
  }
  // A roof is a thin slab (its top, its underside, a narrow edge between): each of its edges comes twice, a few
  // centimetres apart. One of them is drawn, and a fine edge along a strong one is not drawn at all.
  const kept = new Map<string, number[][][]>();
  const cellOf = (q: number[]) => Math.floor(q[0] / TWIN) + ',' + Math.floor(q[1] / TWIN) + ',' + Math.floor(q[2] / TWIN);
  const twin = ([pa, pb]: number[][]) => {
    const mid = [(pa[0] + pb[0]) / 2, (pa[1] + pb[1]) / 2, (pa[2] + pb[2]) / 2];
    const d = [pb[0] - pa[0], pb[1] - pa[1], pb[2] - pa[2]], dl = Math.hypot(d[0], d[1], d[2]);
    const [cx, cy, cz] = cellOf(mid).split(',').map(Number);
    for (let i = -1; i <= 1; i++) for (let j = -1; j <= 1; j++) for (let k = -1; k <= 1; k++) {
      for (const [qa, qb] of kept.get(`${cx + i},${cy + j},${cz + k}`) ?? []) {
        const e = [qb[0] - qa[0], qb[1] - qa[1], qb[2] - qa[2]], el = Math.hypot(e[0], e[1], e[2]);
        if (Math.abs(d[0] * e[0] + d[1] * e[1] + d[2] * e[2]) / (dl * el) < 0.98) continue; // not parallel
        const qm = [(qa[0] + qb[0]) / 2, (qa[1] + qb[1]) / 2, (qa[2] + qb[2]) / 2];
        if (Math.hypot(mid[0] - qm[0], mid[1] - qm[1], mid[2] - qm[2]) < TWIN && Math.abs(dl - el) < Math.max(TWIN, 0.2 * el)) return true;
      }
    }
    const list = kept.get(cellOf(mid));
    if (list) list.push([pa, pb]); else kept.set(cellOf(mid), [[pa, pb]]);
    return false;
  };
  const long = ([pa, pb]: number[][]) => Math.hypot(pa[0] - pb[0], pa[1] - pb[1], pa[2] - pb[2]) >= MIN_FINE;
  const strongOnce = strong.filter((e) => !twin(e)), fineOnce = fine.filter((e) => long(e) && !twin(e));
  for (const l of chain(strongOnce)) b.path(l, false, KIND.shell);
  for (const l of chain(fineOnce)) b.path(l, false, KIND.ridge);
  // its footprint
  const closed = boxBlur(boxBlur(cover, nx, ny, 1, true), nx, ny, 1, false);
  return contours(closed, nx, ny, 0.5)
    .map((r) => simplifyRing(r.map(([i, j]): XY => [x0 + (i + 0.5) * cell, y0 + (j + 0.5) * cell]), Math.max(TRACED, cell * 1.3)))
    .filter((r) => r.length >= 3 && Math.abs(area(r)) >= MIN_BUILDING);
}

/** Whether q lies on triangle ABC (normal n): within PROBE of its plane and inside its edges. */
function onTriangle(q: number[], A: number[], B: number[], C: number[], n: number[]): boolean {
  if (Math.abs((q[0] - A[0]) * n[0] + (q[1] - A[1]) * n[1] + (q[2] - A[2]) * n[2]) > PROBE) return false;
  const side = (p: number[], r: number[]) => {
    const u = [r[0] - p[0], r[1] - p[1], r[2] - p[2]], w = [q[0] - p[0], q[1] - p[1], q[2] - p[2]];
    return (u[1] * w[2] - u[2] * w[1]) * n[0] + (u[2] * w[0] - u[0] * w[2]) * n[1] + (u[0] * w[1] - u[1] * w[0]) * n[2];
  };
  const s1 = side(A, B), s2 = side(B, C), s3 = side(C, A);
  return (s1 >= 0 && s2 >= 0 && s3 >= 0) || (s1 <= 0 && s2 <= 0 && s3 <= 0);
}

/** An outline as drawn: simplified (its wobbles and the steps of a traced grid gone), then smooth: where it bends
 *  gently it becomes a flowing curve, where it turns sharply (a building's corner) the corner stays crisp. */
export function outline(r: XY[], tol = SIMPLIFY): XY[] {
  return smoothRing(simplifyRing(r, tol));
}

/** Chaikin's corner cutting, three times, except at sharp corners: each gentle bend becomes a curve. */
export function smoothRing(r: XY[]): XY[] {
  if (r.length < 3) return r;
  let pts = r.map((p, i) => ({ p, keep: turn(r[(i + r.length - 1) % r.length], p, r[(i + 1) % r.length]) > SHARP }));
  for (let it = 0; it < 3; it++) {
    const out: { p: XY; keep: boolean }[] = [];
    for (let i = 0; i < pts.length; i++) {
      const a = pts[i], b = pts[(i + 1) % pts.length];
      if (a.keep) out.push(a);
      else out.push({ p: [a.p[0] * 0.75 + b.p[0] * 0.25, a.p[1] * 0.75 + b.p[1] * 0.25], keep: false });
      if (!b.keep) out.push({ p: [a.p[0] * 0.25 + b.p[0] * 0.75, a.p[1] * 0.25 + b.p[1] * 0.75], keep: false });
    }
    pts = out;
  }
  return pts.map((x) => x.p);
}

/** Line pieces (two points each) joined into lines where their ends meet (to the centimetre). */
function chain(pieces: number[][][]): number[][][] {
  const key = (p: number[]) => `${Math.round(p[0] * 100)},${Math.round(p[1] * 100)},${Math.round(p[2] * 100)}`;
  const at = new Map<string, number[]>();
  pieces.forEach(([a, b], i) => { for (const k of [key(a), key(b)]) at.set(k, [...(at.get(k) ?? []), i]); });
  const used = new Uint8Array(pieces.length), lines: number[][][] = [];
  const grow = (line: number[][]) => {
    for (;;) {
      const end = line[line.length - 1], next = (at.get(key(end)) ?? []).find((i) => !used[i]);
      if (next == null) return;
      used[next] = 1;
      const [a, b] = pieces[next];
      line.push(key(a) === key(end) ? b : a);
    }
  };
  pieces.forEach((p, i) => {
    if (used[i]) return;
    used[i] = 1;
    const line = [p[0], p[1]];
    grow(line);
    line.reverse();
    grow(line);
    lines.push(line);
  });
  return lines;
}

/** The corners of a building's outline worth a vertical line: where it turns most. */
function corners(r: XY[]): XY[] {
  const n = r.length;
  return r.map((p, i) => ({ p, turn: turn(r[(i + n - 1) % n], p, r[(i + 1) % n]) }))
    .filter((c) => c.turn > CORNER).sort((x, y) => y.turn - x.turn).slice(0, MAX_CORNERS).map((c) => c.p);
}

/** The angle a polyline turns by at b (0: straight on). */
function turn(a: XY, b: XY, c: XY): number {
  const d = Math.atan2(c[1] - b[1], c[0] - b[0]) - Math.atan2(b[1] - a[1], b[0] - a[0]);
  return Math.abs(Math.atan2(Math.sin(d), Math.cos(d)));
}

/** A floor's pieces (slabs) as a few clean shapes: filled into a grid, pieces closer than MERGE joined (a closing),
 *  its outline traced (marching squares) and simplified. `hole`: a ring inside another (a well, a courtyard). */
export function floorShapes(rings: XY[][]): { ring: XY[]; hole: boolean }[] {
  const [x0, y0, x1, y1] = bounds(rings.flat(), MERGE * 3);
  const cell = Math.max(0.75, Math.sqrt((x1 - x0) * (y1 - y0) / 60000));
  const nx = Math.ceil((x1 - x0) / cell), ny = Math.ceil((y1 - y0) / cell);
  // closed (grown, then shrunk back by as much): gaps narrower than MERGE fill, corners stay square
  const radius = Math.max(1, Math.ceil(MERGE / cell / 2));
  let grid = rasterize(rings, x0, y0, cell, nx, ny);
  for (const op of [Math.max, Math.min]) grid = extreme(extreme(grid, nx, ny, radius, true, op), nx, ny, radius, false, op);
  const shapes = contours(grid, nx, ny, 0.5)
    .map((r) => outline(r.map(([i, j]): XY => [x0 + (i + 0.5) * cell, y0 + (j + 0.5) * cell]), Math.max(TRACED, cell * 1.3)))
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

/** The largest (or smallest) value within r cells along one axis. */
function extreme(g: Float32Array, nx: number, ny: number, r: number, alongX: boolean, op: (...v: number[]) => number): Float32Array {
  const out = new Float32Array(g.length);
  const [n, m] = alongX ? [nx, ny] : [ny, nx];
  const at = (line: number, k: number) => (alongX ? line * nx + k : k * nx + line);
  for (let line = 0; line < m; line++) {
    for (let k = 0; k < n; k++) {
      let v = g[at(line, k)];
      for (let d = -r; d <= r; d++) if (k + d >= 0 && k + d < n) v = op(v, g[at(line, k + d)]);
      out[at(line, k)] = v;
    }
  }
  return out;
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

// ---------------------------------------------------------------- road tunnels

/** Pieces of tunnel closer than this (m) at an end are one tunnel (the map's tiles cut them). */
const JOIN = 3;
/** A tunnel shorter than this (m: an underpass under a road) gets no icons. */
const MIN_TUNNEL = 40;

/** Where road tunnels begin and end: the ends of the pieces (in metres) that do not lie on another piece, of tunnels
 *  at least `minLength` long. `portalAt`: whether an end is one to show (not where the map's data stops). */
export function tunnelPortals(pieces: XY[][], portalAt: (p: XY) => boolean = () => true, minLength = MIN_TUNNEL): XY[] {
  const lines = pieces.filter((l) => l.length >= 2);
  const near = new SegmentIndex(lines);
  const parent = lines.map((_, i) => i);
  const root = (i: number): number => (parent[i] === i ? i : (parent[i] = root(parent[i])));
  const free: { piece: number; end: XY }[] = [];
  lines.forEach((l, i) => {
    for (const end of [l[0], l[l.length - 1]]) {
      const other = near.closest(end, JOIN, i);
      if (other < 0) free.push({ piece: i, end });
      else parent[root(i)] = root(other);
    }
  });
  const length = new Map<number, number>();
  lines.forEach((l, i) => {
    let d = 0;
    for (let k = 1; k < l.length; k++) d += Math.hypot(l[k][0] - l[k - 1][0], l[k][1] - l[k - 1][1]);
    length.set(root(i), (length.get(root(i)) ?? 0) + d);
  });
  return free.filter((f) => length.get(root(f.piece))! >= minLength && portalAt(f.end)).map((f) => f.end);
}

/** Whether a point lies within `within` metres of any of `lines`. */
export function nearLines(lines: XY[][], within: number): (p: XY) => boolean {
  const index = new SegmentIndex(lines.filter((l) => l.length >= 2));
  return (p) => index.closest(p, within, -1) >= 0;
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
  // the two fixed ends need not be corners: drop any point that lies on the line between its neighbours
  for (let i = 0; s.length > 3 && i < s.length;) {
    const p = s[(i + s.length - 1) % s.length], q = s[(i + 1) % s.length], c = s[i];
    const len = Math.hypot(q[0] - p[0], q[1] - p[1]);
    const d = len ? Math.abs((q[1] - p[1]) * c[0] - (q[0] - p[0]) * c[1] + q[0] * p[1] - q[1] * p[0]) / len : 0;
    if (d < tol) s.splice(i, 1); else i++;
  }
  return s.length >= 3 ? s : r;
}

// ---------------------------------------------------------------- the walk's stairs

/** A change of level is drawn as a stair: one clean straight slope, RUN metres along the walk for each metre up or
 *  down (a real stair's 17 cm rise on 28 cm treads), no longer than it needs to be; its steps are drawn across it
 *  (stairTreads), about STEP metres apart in height (fewer and larger than real ones, so they read from afar). A lift
 *  goes straight up or down. */
const RUN = 1.65, STEP = 0.75;

/** The walk's points (x, y metres), with the height each is drawn at: level, and where it changes level, a straight
 *  slope no longer than it needs to be, centred on where the walk changes level (moved inwards where the walk begins
 *  or ends too soon for it); a point is put in where each slope begins and ends. `lift(i)`: the change between points
 *  i − 1 and i is a lift: straight up or down. */
export function sloped(xy: number[][], z: number[], lift: (i: number) => boolean = () => false): number[][] {
  // distance along the walk to each point
  const along = [0];
  for (let i = 1; i < xy.length; i++) along.push(along[i - 1] + Math.hypot(xy[i][0] - xy[i - 1][0], xy[i][1] - xy[i - 1][1]));
  const total = along[along.length - 1];
  // each change: where its slope begins and ends along the walk, and from and to which height
  const changes: { a: number; b: number; from: number; to: number }[] = [];
  for (let i = 1; i < xy.length; i++) {
    const dz = z[i] - z[i - 1];
    if (!dz) continue;
    const mid = (along[i] + along[i - 1]) / 2;
    const run = lift(i) ? 0 : Math.min(total, Math.abs(dz) * RUN);
    const a = Math.min(Math.max(mid - run / 2, 0), total - run);
    changes.push({ a, b: a + run, from: z[i - 1], to: z[i] });
  }
  if (!changes.length) return xy.map((p, i) => [p[0], p[1], z[i]]);
  const point = (d: number) => {
    let k = 1;
    while (k < along.length - 1 && along[k] < d) k++;
    const seg = along[k] - along[k - 1], f = seg ? Math.min(1, Math.max(0, (d - along[k - 1]) / seg)) : 0;
    return [xy[k - 1][0] + (xy[k][0] - xy[k - 1][0]) * f, xy[k - 1][1] + (xy[k][1] - xy[k - 1][1]) * f];
  };
  // the height at a distance along the walk (just before it, `before`: a lift's foot)
  const height = (d: number, before = false) => {
    let h = z[0];
    for (const c of changes) {
      if (c.b === c.a) { if (before ? d > c.b : d >= c.b) h += c.to - c.from; }
      else if (d >= c.b) h += c.to - c.from;
      else if (d > c.a) h += (c.to - c.from) * (d - c.a) / (c.b - c.a);
    }
    return h;
  };
  // the walk's own points and the ends of each slope (a lift: its foot and its top, at one spot), in order
  const marks: { d: number; before?: boolean }[] = along.map((d) => ({ d }));
  for (const c of changes) {
    if (c.a === c.b) marks.push({ d: c.a, before: true }, { d: c.a });
    else marks.push({ d: c.a }, { d: c.b });
  }
  marks.sort((x, y) => x.d - y.d || (x.before ? -1 : 0) - (y.before ? -1 : 0));
  const out: number[][] = [];
  for (const m of marks) {
    const q = point(m.d), p = [q[0], q[1], height(m.d, m.before)];
    const last = out[out.length - 1];
    if (!last || Math.hypot(p[0] - last[0], p[1] - last[1]) > 1e-6 || Math.abs(p[2] - last[2]) > 1e-6) out.push(p);
  }
  return out;
}

/** The steps across a walk's slopes (from sloped()): for each, the middle of its edge (x, y, z) and the way the walk
 *  goes there (ux, uy, a unit vector). A stair is the run of sloping pieces between two level ones (the walk's own
 *  points may lie on it, where it turns): its steps are spread evenly over all of it. A lift has none. */
export function stairTreads(pts: number[][]): number[][] {
  const out: number[][] = [];
  const sloping = (i: number) => {
    const len = Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]);
    return len >= 0.05 && pts[i][2] !== pts[i - 1][2];
  };
  for (let i = 1; i < pts.length; i++) {
    if (!sloping(i)) continue;
    let j = i;
    while (j + 1 < pts.length && sloping(j + 1) && Math.sign(pts[j + 1][2] - pts[j][2]) === Math.sign(pts[i][2] - pts[i - 1][2])) j++;
    // the stair from point i − 1 to point j: its steps at even heights along it
    const z0 = pts[i - 1][2], dz = pts[j][2] - z0, n = Math.max(1, Math.round(Math.abs(dz) / STEP));
    for (let k = 1; k < n; k++) {
      const h = z0 + dz * k / n;
      let m = i;
      while (m < j && (pts[m][2] - h) * Math.sign(dz) < 0) m++;
      const [ax, ay, az] = pts[m - 1], [bx, by, bz] = pts[m];
      const f = (h - az) / (bz - az), len = Math.hypot(bx - ax, by - ay);
      out.push([ax + (bx - ax) * f, ay + (by - ay) * f, h, (bx - ax) / len, (by - ay) / len]);
    }
    i = j;
  }
  return out;
}
