// ---------- Protocol buffers, read by hand ----------
// For the two formats the page reads before (or without) the API's generated code: the engine's platform tiles
// (src/platform-tile.ts) and the base map's vector tiles (src/vector-lines.ts). Every read is checked against the end
// of what is read: bytes cut short, or a length that runs past them, throw instead of being read as if they were
// there. Pure: Node tests and tools use it as the page does.

const decoder = typeof TextDecoder !== 'undefined' ? new TextDecoder() : null;
function utf8(b: Uint8Array, s: number, e: number): string {
  if (decoder) return decoder.decode(b.subarray(s, e));
  let out = '';
  for (let i = s; i < e; i++) out += String.fromCharCode(b[i]);
  return out;
}
const cutShort = () => new Error('pbf: cut short');

/** A reader of the bytes buf[start, end): `pos` is where the next read starts. */
export class Pbf {
  readonly buf: Uint8Array;
  readonly end: number;
  pos: number;
  private view: DataView | null = null;
  constructor(buf: Uint8Array, start = 0, end = buf.length) {
    if (start < 0 || start > end || end > buf.length) throw cutShort();
    this.buf = buf; this.pos = start; this.end = end;
  }
  varint(): number {
    let v = 0, shift = 1;
    for (let i = 0; i < 10; i++) {
      if (this.pos >= this.end) throw cutShort();
      const b = this.buf[this.pos++];
      v += (b & 0x7f) * shift;
      if (b < 0x80) return v;
      shift *= 128;
    }
    throw new Error('pbf: a number too long');
  }
  /** The next field: its number and wire type; null at the end. */
  tag(): [field: number, wire: number] | null {
    if (this.pos >= this.end) return null;
    const t = this.varint();
    return [Math.floor(t / 8), t & 7];
  }
  /** A length-delimited field's bytes, as a reader of their own; this one goes on after them. */
  sub(): Pbf {
    const n = this.varint();
    if (this.pos + n > this.end) throw cutShort();
    const r = new Pbf(this.buf, this.pos, this.pos + n);
    this.pos += n;
    return r;
  }
  string(): string { const r = this.sub(); return utf8(r.buf, r.pos, r.end); }
  /** Where the next n bytes start, past which it goes on. */
  private take(n: number): number {
    if (this.pos + n > this.end) throw cutShort();
    this.pos += n;
    return this.pos - n;
  }
  private data(): DataView { return (this.view ??= new DataView(this.buf.buffer, this.buf.byteOffset, this.buf.byteLength)); }
  /** sfixed32 (and fixed32 read as signed). */
  fixed32(): number { const at = this.take(4); return this.data().getInt32(at, true); }
  float(): number { const at = this.take(4); return this.data().getFloat32(at, true); }
  double(): number { const at = this.take(8); return this.data().getFloat64(at, true); }
  /** Passes over a field of this wire type (what a reader does with one it does not know). */
  skip(wire: number): void {
    if (wire === 0) this.varint();
    else if (wire === 1) this.take(8);
    else if (wire === 2) this.sub();
    else if (wire === 5) this.take(4);
    else throw new Error('pbf: wire type ' + wire);
  }
}
