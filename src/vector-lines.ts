import { tileLat, tileLng } from './geo.ts';

export interface TileLine { cls: string; tunnel: boolean; bridge: boolean; oneway: boolean; pts: LngLat[] }
type Pt2 = [number, number];

const utf8 = new TextDecoder();
const zigzag = (n: number) => (n >>> 1) ^ -(n & 1);
const FIXED_SKIP: Record<number, number> = { 1: 8, 5: 4 };

class Pbf {
  buf: Uint8Array; pos: number; end: number;
  constructor(buf: Uint8Array, pos = 0, end = buf.length) { this.buf = buf; this.pos = pos; this.end = end; }
  varint(): number {
    let r = 0, s = 1, x: number;
    do { x = this.buf[this.pos++]; r += (x & 0x7f) * s; s *= 128; } while (x >= 0x80);
    return r;
  }
  sub() { const n = this.varint(), s = this.pos; this.pos += n; return new Pbf(this.buf, s, this.pos); }
  str() { const s = this.sub(); return utf8.decode(this.buf.subarray(s.pos, s.end)); }
  skip(w: number) {
    if (w === 0) this.varint();
    else if (w === 2) this.pos += this.varint();
    else if (FIXED_SKIP[w]) this.pos += FIXED_SKIP[w];
    else throw new Error('pbf: wire type ' + w);
  }
}

export function tileLines(buf: Uint8Array, z: number, x: number, y: number, layer: string, classes: Set<string>, cut = true): TileLine[] {
  const p = new Pbf(buf), out: TileLine[] = [];
  while (p.pos < p.end) {
    const tag = p.varint();
    if (tag >> 3 !== 3 || (tag & 7) !== 2) { p.skip(tag & 7); continue; }
    const lp = p.sub(), keys: string[] = [], values: (string | number | boolean | null)[] = [], feats: Pbf[] = [];
    let name = '', extent = 4096;
    while (lp.pos < lp.end) {
      const t = lp.varint(), f = t >> 3;
      if (f === 1) { name = lp.str(); if (name !== layer) break; }
      else if (f === 2) feats.push(lp.sub());
      else if (f === 3) keys.push(lp.str());
      else if (f === 4) {
        const vp = lp.sub();
        let v: string | number | boolean | null = null;
        while (vp.pos < vp.end) {
          const vt = vp.varint(), vf = vt >> 3;
          if (vf === 1) v = vp.str();
          else if (vf === 4 || vf === 5) v = vp.varint();
          else if (vf === 6) v = zigzag(vp.varint());
          else if (vf === 7) v = !!vp.varint();
          else vp.skip(vt & 7);
        }
        values.push(v);
      } else if (f === 5) extent = lp.varint();
      else lp.skip(t & 7);
    }
    if (name !== layer) continue;
    const kClass = keys.indexOf('class'), kBrunnel = keys.indexOf('brunnel'), kOneway = keys.indexOf('oneway');
    const box: [number, number, number, number] = [0, 0, extent, extent];
    for (const fp of feats) {
      let type = 0, cls = '', tunnel = false, bridge = false, oneway = false, gp: Pbf | null = null;
      while (fp.pos < fp.end) {
        const t = fp.varint(), f = t >> 3, w = t & 7;
        if (f === 2 && w === 2) {
          const tp = fp.sub();
          while (tp.pos < tp.end) {
            const k = tp.varint(), v = values[tp.varint()];
            if (k === kClass) cls = String(v);
            else if (k === kBrunnel) { tunnel = v === 'tunnel'; bridge = v === 'bridge'; }
            else if (k === kOneway) oneway = v === 1;
          }
        } else if (f === 3) type = fp.varint();
        else if (f === 4 && w === 2) gp = fp.sub();
        else fp.skip(w);
      }
      if (type !== 2 || !gp || !classes.has(cls)) continue;
      let cx = 0, cy = 0, cmd = 0, cnt = 0, line: Pt2[] = [];
      const flush = () => {
        if (line.length > 1) {
          for (const part of cut ? clipToBox(line, box) : [line]) {
            out.push({ cls, tunnel, bridge, oneway, pts: part.map(([a, b]) => [tileLng(x + a / extent, z), tileLat(y + b / extent, z)]) });
          }
        }
        line = [];
      };
      while (gp.pos < gp.end) {
        if (!cnt) { const c = gp.varint(); cmd = c & 7; cnt = c >> 3; if (cmd === 7) { cnt = 0; continue; } }
        cnt--; cx += zigzag(gp.varint()); cy += zigzag(gp.varint());
        if (cmd === 1) flush();
        line.push([cx, cy]);
      }
      flush();
    }
  }
  return out;
}

export function clipToBox(line: Pt2[], [x0, y0, x1, y1]: [number, number, number, number]): Pt2[][] {
  const parts: Pt2[][] = [];
  let cur: Pt2[] = [];
  for (let k = 1; k < line.length; k++) {
    const a = line[k - 1], b = line[k], dx = b[0] - a[0], dy = b[1] - a[1];
    let t0 = 0, t1 = 1, ok = true;
    for (const [p, q] of [[-dx, a[0] - x0], [dx, x1 - a[0]], [-dy, a[1] - y0], [dy, y1 - a[1]]]) {
      if (p === 0) { if (q < 0) { ok = false; break; } continue; }
      const r = q / p;
      if (p < 0) { if (r > t1) { ok = false; break; } if (r > t0) t0 = r; }
      else { if (r < t0) { ok = false; break; } if (r < t1) t1 = r; }
    }
    if (!ok || t1 <= t0) { if (cur.length > 1) parts.push(cur); cur = []; continue; }
    const p0: Pt2 = [a[0] + dx * t0, a[1] + dy * t0], p1: Pt2 = [a[0] + dx * t1, a[1] + dy * t1], last = cur[cur.length - 1];
    if (!last || last[0] !== p0[0] || last[1] !== p0[1]) { if (cur.length > 1) parts.push(cur); cur = [p0]; }
    cur.push(p1);
  }
  if (cur.length > 1) parts.push(cur);
  return parts;
}
