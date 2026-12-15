// The lines of one layer of a Mapbox vector tile (the swisstopo base map's `transportation`: rails, tram tracks and
// roads), decoded without the map: the live vehicles are laid onto the lines the map draws (src/live-snap.ts), from
// the tiles themselves, so what they are laid onto does not depend on which tiles the map happens to hold, or on its
// view (the satellite view draws none). Pure: Node tests and tools use it as the page does.
//
// The format: https://github.com/mapbox/vector-tile-spec (protocol buffers). Only what lines need is read.

import { tileLat, tileLng } from './geo.ts';

/** A line of a tile: its class, whether it runs in a tunnel or on a bridge, whether it is one way (a road), its points [lon, lat]. */
export interface TileLine { cls: string; tunnel: boolean; bridge: boolean; oneway: boolean; pts: LngLat[] }

// ---- protocol buffers, read by hand: varints, lengths, skipping ----
// For the two formats the page reads before (or without) the API's generated code: the engine's platform tiles
// (src/platform-tiles.ts) and the base map's vector tiles. Every read is checked against the end of what is read:
// bytes cut short, or a length that runs past them, throw instead of being read as if they were there.
const cutShort = () => new Error('pbf: cut short');
export class Pbf {
  buf: Uint8Array; pos: number; end: number;
  private view: DataView | null = null;
  constructor(buf: Uint8Array, start = 0, end = buf.length) {
    if (start < 0 || start > end || end > buf.length) throw cutShort();
    this.buf = buf; this.pos = start; this.end = end;
  }
  varint(): number {
    const b = this.buf;
    let r = 0, s = 1;
    for (let i = 0; i < 10; i++) {
      if (this.pos >= this.end) throw cutShort();
      const x = b[this.pos++]; r += (x & 0x7f) * s;
      if (x < 0x80) return r;
      s *= 128;
    }
    throw new Error('pbf: a number too long');
  }
  tag(): [field: number, wire: number] | null { if (this.pos >= this.end) return null; const t = this.varint(); return [Math.floor(t / 8), t & 7]; }
  sub(): Pbf { const n = this.varint(); if (this.pos + n > this.end) throw cutShort(); const r = new Pbf(this.buf, this.pos, this.pos + n); this.pos += n; return r; }
  private take(n: number): number { if (this.pos + n > this.end) throw cutShort(); return (this.pos += n) - n; }
  private data(): DataView { return (this.view ??= new DataView(this.buf.buffer, this.buf.byteOffset, this.buf.byteLength)); }
  fixed32(): number { return this.data().getInt32(this.take(4), true); }
  float(): number { return this.data().getFloat32(this.take(4), true); }
  double(): number { return this.data().getFloat64(this.take(8), true); }
  skip(wire: number) {
    if (wire === 0) this.varint();
    else if (wire === 1) this.take(8);
    else if (wire === 2) this.sub();
    else if (wire === 5) this.take(4);
    else throw new Error('pbf: wire type ' + wire);
  }
  string(): string {
    const r = this.sub();
    return utf8(r.buf, r.pos, r.end);
  }
}
const decoder = typeof TextDecoder !== 'undefined' ? new TextDecoder() : null;
function utf8(b: Uint8Array, s: number, e: number): string {
  if (decoder) return decoder.decode(b.subarray(s, e));
  let out = '';
  for (let i = s; i < e; i++) out += String.fromCharCode(b[i]);
  return out;
}

const zigzag = (n: number) => (n >>> 1) ^ -(n & 1);

/** A value of a layer: only strings and numbers matter here. */
function readValue(p: Pbf): string | number | boolean | null {
  const end = p.varint() + p.pos;
  let v: string | number | boolean | null = null;
  while (p.pos < end) {
    const tag = p.varint(), f = tag >> 3, w = tag & 7;
    if (f === 1) v = p.string();
    else if (f === 4 || f === 5) v = p.varint();
    else if (f === 6) v = zigzag(p.varint());
    else if (f === 7) v = !!p.varint();
    else if (f === 2) v = p.float();
    else if (f === 3) v = p.double();
    else p.skip(w);
  }
  p.pos = end;
  return v;
}

/** The lines of layer `layer` in tile z/x/y (its bytes, as fetched: not gzipped) whose `class` is one of `classes`, cut
 *  to the tile's own square (a tile repeats a little of its neighbours' lines around its edge: cut, two neighbouring
 *  tiles' lines meet without overlapping; `cut` false: as the tile has them, as the map's querySourceFeatures gives them). */
export function tileLines(buf: Uint8Array, z: number, x: number, y: number, layer: string, classes: Set<string>, cut = true): TileLine[] {
  const p = new Pbf(buf);
  const out: TileLine[] = [];
  while (p.pos < p.end) {
    const tag = p.varint();
    if (tag >> 3 !== 3 || (tag & 7) !== 2) { p.skip(tag & 7); continue; }
    const end = p.varint() + p.pos;
    // a layer: its name first (in practice); its keys and values after its features, so features are remembered
    let name = '', extent = 4096;
    const keys: string[] = [], values: (string | number | boolean | null)[] = [], feats: [number, number, number, number][] = [];
    const lp = new Pbf(buf, p.pos, end);
    while (lp.pos < end) {
      const t = lp.varint(), f = t >> 3, w = t & 7;
      if (f === 1) { name = lp.string(); if (name !== layer) break; }
      else if (f === 2) { const n = lp.varint(); feats.push([lp.pos, lp.pos + n, 0, 0]); lp.pos += n; }
      else if (f === 3) keys.push(lp.string());
      else if (f === 4) values.push(readValue(lp));
      else if (f === 5) extent = lp.varint();
      else lp.skip(w);
    }
    p.pos = end;
    if (name !== layer) continue;
    const kClass = keys.indexOf('class'), kBrunnel = keys.indexOf('brunnel'), kOneway = keys.indexOf('oneway');
    const lon = (px: number) => tileLng(x + px / extent, z), lat = (py: number) => tileLat(y + py / extent, z);
    for (const [s, e] of feats) {
      const fp = new Pbf(buf, s, e);
      let type = 0, cls = '', tunnel = false, bridge = false, oneway = false, gs = -1, ge = -1;
      while (fp.pos < e) {
        const t = fp.varint(), f = t >> 3, w = t & 7;
        if (f === 2 && w === 2) {
          const te = fp.varint() + fp.pos;
          while (fp.pos < te) {
            const k = fp.varint(), v = values[fp.varint()];
            if (k === kClass) cls = String(v);
            else if (k === kBrunnel) { tunnel = v === 'tunnel'; bridge = v === 'bridge'; }
            else if (k === kOneway) oneway = v === 1;
          }
        } else if (f === 3) type = fp.varint();
        else if (f === 4 && w === 2) { const n2 = fp.varint(); gs = fp.pos; ge = fp.pos + n2; fp.pos = ge; }
        else fp.skip(w);
      }
      if (type !== 2 || gs < 0 || !classes.has(cls)) continue;
      // the geometry: MoveTo / LineTo commands, zigzag deltas in tile units
      const gp = new Pbf(buf, gs, ge);
      let cx = 0, cy = 0, cmd = 0, cnt = 0;
      let line: [number, number][] = [];
      const flush = () => { if (line.length > 1) for (const part of cut ? clipToBox(line, [0, 0, extent, extent]) : [line]) out.push({ cls, tunnel, bridge, oneway, pts: part.map(([a, b]) => [lon(a), lat(b)] as LngLat) }); line = []; };
      while (gp.pos < ge) {
        if (!cnt) { const c = gp.varint(); cmd = c & 7; cnt = c >> 3; if (cmd === 7) { cnt = 0; continue; } }
        cnt--;
        cx += zigzag(gp.varint()); cy += zigzag(gp.varint());
        if (cmd === 1) flush();
        line.push([cx, cy]);
      }
      flush();
    }
  }
  return out;
}

/** A line cut to a box [x0, y0, x1, y1]: the parts of it inside. */
export function clipToBox(line: [number, number][], box: [number, number, number, number]): [number, number][][] {
  const parts: [number, number][][] = [];
  let cur: [number, number][] = [];
  for (let k = 1; k < line.length; k++) {
    const seg = clipSeg(line[k - 1], line[k], box);
    if (!seg) { if (cur.length > 1) parts.push(cur); cur = []; continue; }
    const [a, b] = seg;
    const last = cur[cur.length - 1];
    if (!last || last[0] !== a[0] || last[1] !== a[1]) { if (cur.length > 1) parts.push(cur); cur = [a]; }
    cur.push(b);
  }
  if (cur.length > 1) parts.push(cur);
  return parts;
}
// Liang–Barsky
function clipSeg(a: [number, number], b: [number, number], [x0, y0, x1, y1]: [number, number, number, number]): [[number, number], [number, number]] | null {
  const dx = b[0] - a[0], dy = b[1] - a[1];
  let t0 = 0, t1 = 1;
  for (const [p, q] of [[-dx, a[0] - x0], [dx, x1 - a[0]], [-dy, a[1] - y0], [dy, y1 - a[1]]]) {
    if (p === 0) { if (q < 0) return null; continue; }
    const r = q / p;
    if (p < 0) { if (r > t1) return null; if (r > t0) t0 = r; } else { if (r < t0) return null; if (r < t1) t1 = r; }
  }
  if (t1 - t0 <= 0) return null;
  return [[a[0] + dx * t0, a[1] + dy * t0], [a[0] + dx * t1, a[1] + dy * t1]];
}

/** The rings of the polygons of layer `layer` whose property `key` is one of `values`, in the tile's own units (the
 *  layer's `extent` a tile side; a tile's polygons reach a little beyond it), each ring flat: x0, y0, x1, y1, …
 *  For the base map's border (swisstopo's tiles carry the polygons of Switzerland and Liechtenstein, in its layer
 *  `administrative_unit`: src/map-tiles.ts). */
export function tileRings(buf: Uint8Array, layer: string, key: string, values: Set<string>): { extent: number; rings: number[][] } {
  const p = new Pbf(buf);
  const rings: number[][] = [];
  let extent = 4096;
  while (p.pos < p.end) {
    const tag = p.varint();
    if (tag >> 3 !== 3 || (tag & 7) !== 2) { p.skip(tag & 7); continue; }
    const end = p.varint() + p.pos;
    let name = '';
    const keys: string[] = [], vals: (string | number | boolean | null)[] = [], feats: [number, number][] = [];
    const lp = new Pbf(buf, p.pos, end);
    while (lp.pos < end) {
      const t = lp.varint(), f = t >> 3, w = t & 7;
      if (f === 1) { name = lp.string(); if (name !== layer) break; }
      else if (f === 2) { const n = lp.varint(); feats.push([lp.pos, lp.pos + n]); lp.pos += n; }
      else if (f === 3) keys.push(lp.string());
      else if (f === 4) vals.push(readValue(lp));
      else if (f === 5) extent = lp.varint();
      else lp.skip(w);
    }
    p.pos = end;
    if (name !== layer) continue;
    const kKey = keys.indexOf(key);
    for (const [s, e] of feats) {
      const fp = new Pbf(buf, s, e);
      let type = 0, wanted = false, gs = -1, ge = -1;
      while (fp.pos < e) {
        const t = fp.varint(), f = t >> 3, w = t & 7;
        if (f === 2 && w === 2) {
          const te = fp.varint() + fp.pos;
          while (fp.pos < te) { const k = fp.varint(), v = vals[fp.varint()]; if (k === kKey && values.has(String(v))) wanted = true; }
        } else if (f === 3) type = fp.varint();
        else if (f === 4 && w === 2) { const n2 = fp.varint(); gs = fp.pos; ge = fp.pos + n2; fp.pos = ge; }
        else fp.skip(w);
      }
      if (type !== 3 || gs < 0 || !wanted) continue;
      const gp = new Pbf(buf, gs, ge);
      let cx = 0, cy = 0, cmd = 0, cnt = 0, ring: number[] = [];
      while (gp.pos < ge) {
        if (!cnt) {
          const c = gp.varint();
          cmd = c & 7;
          cnt = c >> 3;
          if (cmd === 7) { if (ring.length >= 6) rings.push(ring); ring = []; cnt = 0; continue; }
        }
        cnt--;
        cx += zigzag(gp.varint());
        cy += zigzag(gp.varint());
        if (cmd === 1 && ring.length) { if (ring.length >= 6) rings.push(ring); ring = []; }
        ring.push(cx, cy);
      }
      if (ring.length >= 6) rings.push(ring);
    }
  }
  return { extent, rings };
}

/** Even-odd point-in-rings test (holes invert). */
export function inRings(rings: number[][], x: number, y: number): boolean {
  let inside = false;
  for (const r of rings) {
    for (let i = 0, j = r.length - 2; i < r.length; j = i, i += 2) {
      const yi = r[i + 1], yj = r[j + 1];
      if ((yi > y) !== (yj > y) && x < ((r[j] - r[i]) * (y - yi)) / (yj - yi) + r[i]) inside = !inside;
    }
  }
  return inside;
}

/** The layers of a tile whose lines and polygons are names or stand up from the map (a road's name along it, a lake's,
 *  a building): what a fill laid over the ground does not hide. */
const NAMED_SHAPES = new Set(['transportation_name', 'water_name', 'building']);
/**
 * A tile without what lies inside `rings` (in units of `extent` a tile side: tileRings()) and would show through a
 * fill laid over them: every point (a name, an icon, a house number), and the lines and polygons of NAMED_SHAPES, by a
 * point of theirs (a line's middle vertex, a polygon's first). Everything else is kept as it is: the tile's bytes, with
 * those features left out. For the tiles of the base map outside Switzerland that cross the border (src/map-tiles.ts):
 * swisstopo's map lies over them inside it, and its own names are there.
 */
export function withoutInside(tile: Uint8Array, rings: number[][], extent: number): Uint8Array {
  if (!rings.length) return tile;
  const p = new Pbf(tile);
  const parts: Uint8Array[] = [];
  let kept = 0, changed = false;
  while (p.pos < p.end) {
    const start = p.pos, tag = p.varint();
    if (tag >> 3 !== 3 || (tag & 7) !== 2) { p.skip(tag & 7); continue; }
    const end = p.varint() + p.pos, body = p.pos;
    const fields: [from: number, to: number, feature: boolean][] = [];
    let name = '', own = 4096;
    const lp = new Pbf(tile, body, end);
    while (lp.pos < end) {
      const at = lp.pos, t = lp.varint(), f = t >> 3, w = t & 7;
      if (f === 1) name = lp.string();
      else if (f === 5) own = lp.varint();
      else lp.skip(w);
      fields.push([at, lp.pos, f === 2 && w === 2]);
    }
    p.pos = end;
    const shapes = NAMED_SHAPES.has(name), scale = extent / own;
    const drop = new Set<number>();
    fields.forEach(([from, to, feature], i) => {
      if (!feature) return;
      const fp = new Pbf(tile, from, to);
      fp.varint();
      const fe = fp.varint() + fp.pos;
      let type = 0, gs = -1, ge = -1;
      while (fp.pos < fe) {
        const t = fp.varint(), f = t >> 3, w = t & 7;
        if (f === 3) type = fp.varint();
        else if (f === 4 && w === 2) { const n = fp.varint(); gs = fp.pos; ge = fp.pos + n; fp.pos = ge; }
        else fp.skip(w);
      }
      if (gs < 0 || !(type === 1 || (shapes && (type === 2 || type === 3)))) return;
      const gp = new Pbf(tile, gs, ge), xs: number[] = [], ys: number[] = [];
      let cx = 0, cy = 0, cmd = 0, cnt = 0;
      while (gp.pos < ge) {
        if (!cnt) { const c = gp.varint(); cmd = c & 7; cnt = c >> 3; if (cmd === 7 || (cmd === 1 && xs.length)) break; }
        cnt--;
        cx += zigzag(gp.varint());
        cy += zigzag(gp.varint());
        xs.push(cx);
        ys.push(cy);
        if (type !== 2) break;
      }
      if (!xs.length) return;
      const k = type === 2 ? xs.length >> 1 : 0;
      if (inRings(rings, xs[k] * scale, ys[k] * scale)) drop.add(i);
    });
    if (!drop.size) continue;
    changed = true;
    parts.push(tile.subarray(kept, start));
    const keep = fields.filter((_, i) => !drop.has(i));
    let size = 0;
    for (const [from, to] of keep) size += to - from;
    const head = [0x1a];
    for (let n = size; ; n = Math.floor(n / 128)) { if (n > 127) head.push((n & 127) | 128); else { head.push(n); break; } }
    parts.push(Uint8Array.from(head));
    for (let i = 0; i < keep.length;) {
      let j = i;
      while (j + 1 < keep.length && keep[j + 1][0] === keep[j][1]) j++;
      parts.push(tile.subarray(keep[i][0], keep[j][1]));
      i = j + 1;
    }
    kept = end;
  }
  if (!changed) return tile;
  parts.push(tile.subarray(kept));
  const out = new Uint8Array(parts.reduce((s, b) => s + b.length, 0));
  let at = 0;
  for (const part of parts) { out.set(part, at); at += part.length; }
  return out;
}
