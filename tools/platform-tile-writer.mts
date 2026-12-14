// A platform tile written (format "pf1": src/platform-tile.ts reads it): for the tests, which make the tiles an engine
// would serve. By hand, as the app reads them: tools/test_platform_tiles.mts checks it writes what protobuf's own
// writer does, byte for byte.
import type { TileEdge, TileStation } from '../src/platform-tile.ts';

class Writer {
  out: number[] = [];
  varint(v: number) { while (v >= 0x80) { this.out.push((v % 128) | 0x80); v = Math.floor(v / 128); } this.out.push(v); }
  tag(field: number, wire: number) { this.varint(field * 8 + wire); }
  bytes(field: number, b: ArrayLike<number>) { this.tag(field, 2); this.varint(b.length); for (let i = 0; i < b.length; i++) this.out.push(b[i]); }
  text(field: number, s: string) { if (s) this.bytes(field, ENC.encode(s)); }
  fixed32(field: number, v: number) { this.tag(field, 5); const b = new DataView(new ArrayBuffer(4)); b.setInt32(0, v, true); this.out.push(b.getUint8(0), b.getUint8(1), b.getUint8(2), b.getUint8(3)); }
  float(field: number, v: number) { this.tag(field, 5); const b = new DataView(new ArrayBuffer(4)); b.setFloat32(0, v, true); this.out.push(b.getUint8(0), b.getUint8(1), b.getUint8(2), b.getUint8(3)); }
}
const ENC = new TextEncoder();
function coordBytes([lng, lat]: readonly [number, number]): number[] {
  const w = new Writer();
  w.fixed32(1, Math.round(lat * 1e7));
  w.fixed32(2, Math.round(lng * 1e7));
  return w.out;
}
/** A tile of these stations (in the order given). */
export function writePlatformTile(stations: readonly (Omit<Partial<TileStation>, 'edges'> & { id: string; pos: readonly [number, number]; edges?: readonly (Partial<TileEdge> & { pos: readonly [number, number] })[] })[]): Uint8Array {
  const tile = new Writer();
  for (const s of stations) {
    const w = new Writer();
    w.text(1, s.id);
    w.text(2, s.name ?? '');
    w.bytes(3, coordBytes(s.pos));
    if (s.modes?.length) { const m = new Writer(); for (const x of s.modes) m.varint(x); w.bytes(4, m.out); }
    for (const e of s.edges ?? []) {
      const x = new Writer();
      x.text(1, e.id ?? '');
      x.text(2, e.sloid ?? '');
      x.text(3, e.label ?? '');
      x.text(4, e.sectors ?? '');
      x.bytes(5, coordBytes(e.pos));
      if (e.bearing != null) x.float(6, e.bearing);
      if (e.level != null) x.float(7, e.level);
      if (e.precision) { x.tag(8, 0); x.varint(e.precision); }
      x.text(9, e.source ?? '');
      if (e.modes?.length) { const m = new Writer(); for (const v of e.modes) m.varint(v); x.bytes(10, m.out); }
      w.bytes(5, x.out);
    }
    tile.bytes(1, w.out);
  }
  return Uint8Array.from(tile.out);
}
