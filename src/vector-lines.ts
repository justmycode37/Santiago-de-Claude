import { tileLat, tileLng } from './geo.ts';
export interface TileLine { cls: string; tunnel: boolean; bridge: boolean; oneway: boolean; pts: LngLat[] }
type Pt2 = [number, number];
const utf8 = new TextDecoder(), zigzag = (n: number) => (n >>> 1) ^ -(n & 1);
export function tileLines(buf: Uint8Array, z: number, x: number, y: number, layer: string, classes: Set<string>, cut = true): TileLine[] {
  const out: TileLine[] = [];
  let pos = 0;
  const varint = (r = 0) => {
    for (let s = 1, b = 0x80; b >= 0x80; s *= 128) r += ((b = buf[pos++]) & 0x7f) * s;
    return r;
  };
  const span = (n = varint()): Pt2 => [pos, (pos += n)], str = () => utf8.decode(buf.subarray(...span()));
  const skip = (w: number) => {
    if (w === 0) varint();
    else if (w === 1 || w === 2 || w === 5) pos += w === 2 ? varint() : w === 1 ? 8 : 4;
    else throw new Error('pbf: wire type ' + w);
  };
  const scan = (s: number, e: number, fn: (f: number, w: number) => unknown) => {
    for (pos = s; pos < e; ) {
      const t = varint(), r = fn(t >> 3, t & 7);
      if (r === 'stop') break;
      if (r === undefined) skip(t & 7);
    }
    return (pos = e);
  };
  scan(0, buf.length, (tf, tw) => {
    if (tf !== 3 || tw !== 2) return;
    const [ls, le] = span(), keys: string[] = [], values: unknown[] = [], feats: Pt2[] = [];
    let name = '', extent = 4096;
    scan(ls, le, (f) => {
      if (f !== 4) return f === 1 ? (name = str()) === layer || 'stop' : f === 2 ? feats.push(span()) : f === 3 ? keys.push(str()) : f === 5 ? (extent = varint()) : undefined;
      const i = values.push(null) - 1;
      return scan(...span(), (vf) => (vf === 1 || (vf >= 4 && vf <= 7)
        ? (values[i] = vf === 1 ? str() : vf === 6 ? zigzag(varint()) : vf === 7 ? !!varint() : varint()) : undefined));
    });
    if (name !== layer) return 1;
    const tagKeys = [keys.indexOf('class'), keys.indexOf('brunnel'), keys.indexOf('oneway')], box: [number, number, number, number] = [0, 0, extent, extent];
    for (const [fs, fe] of feats) {
      let type = 0, gp: Pt2 | null = null;
      const tv: Record<number, unknown> = {};
      scan(fs, fe, (f, w) => {
        if (f !== 2 || w !== 2) return f === 3 ? (type = varint()) : f === 4 && w === 2 ? (gp = span()) : undefined;
        for (const te = varint() + pos; pos < te; ) tv[tagKeys.indexOf(varint())] = values[varint()];
        return 1;
      });
      if (type !== 2 || !gp || !classes.has(String(tv[0] ?? ''))) continue;
      const [gs, ge] = gp as Pt2, props = { cls: String(tv[0]), tunnel: tv[1] === 'tunnel', bridge: tv[1] === 'bridge', oneway: tv[2] === 1 }, lines: Pt2[][] = [];
      for (let cx = 0, cy = 0, cur = [] as Pt2[], c = (pos = gs); pos < ge; )
        if (((c = varint()) & 7) !== 7) for (let n = c >> 3; n--; ) {
          if ((c & 7) === 1 || !cur.length) lines.push((cur = []));
          cur.push([(cx += zigzag(varint())), (cy += zigzag(varint()))]);
        }
      for (const l of lines) if (l.length > 1) for (const part of cut ? clipToBox(l, box) : [l])
        out.push({ ...props, pts: part.map(([a, b]) => [tileLng(x + a / extent, z), tileLat(y + b / extent, z)]) });
    }
    return (pos = le);
  });
  return out;
}
export function clipToBox(line: Pt2[], [x0, y0, x1, y1]: [number, number, number, number]): Pt2[][] {
  const parts: Pt2[][] = [];
  for (let k = 1, cur = [] as Pt2[]; k < line.length; k++) {
    const [ax, ay] = line[k - 1], dx = line[k][0] - ax, dy = line[k][1] - ay;
    let t0 = 0, t1 = 1;
    for (const [p, q] of [[-dx, ax - x0], [dx, x1 - ax], [-dy, ay - y0], [dy, y1 - ay]])
      if (p) p < 0 ? (t0 = Math.max(t0, q / p)) : (t1 = Math.min(t1, q / p));
      else if (q < 0) t1 = -1;
    if (t1 <= t0) cur = [];
    else {
      const p0: Pt2 = [ax + dx * t0, ay + dy * t0], last = cur.at(-1);
      if (!last || last[0] !== p0[0] || last[1] !== p0[1]) parts.push((cur = [p0]));
      cur.push([ax + dx * t1, ay + dy * t1]);
    }
  }
  return parts;
}
