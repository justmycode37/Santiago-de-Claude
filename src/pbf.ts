// Minimal checked protobuf wire reader for platform tiles and Mapbox vector tiles (runs without @bufbuild/protobuf).
const decoder = typeof TextDecoder !== 'undefined' ? new TextDecoder() : null;
const cutShort = () => new Error('pbf: cut short');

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
  tag(): [field: number, wire: number] | null {
    if (this.pos >= this.end) return null;
    const t = this.varint();
    return [Math.floor(t / 8), t & 7];
  }
  sub(): Pbf {
    const n = this.varint();
    if (this.pos + n > this.end) throw cutShort();
    const r = new Pbf(this.buf, this.pos, this.pos + n);
    this.pos += n;
    return r;
  }
  string(): string {
    const r = this.sub();
    if (decoder) return decoder.decode(r.buf.subarray(r.pos, r.end));
    let out = '';
    for (let i = r.pos; i < r.end; i++) out += String.fromCharCode(r.buf[i]);
    return out;
  }
  private take(n: number): number { if (this.pos + n > this.end) throw cutShort(); return (this.pos += n) - n; }
  private data(): DataView { return (this.view ??= new DataView(this.buf.buffer, this.buf.byteOffset, this.buf.byteLength)); }
  fixed32(): number { return this.data().getInt32(this.take(4), true); }
  float(): number { return this.data().getFloat32(this.take(4), true); }
  double(): number { return this.data().getFloat64(this.take(8), true); }
  skip(wire: number): void {
    if (wire === 0) this.varint();
    else if (wire === 1) this.take(8);
    else if (wire === 2) this.sub();
    else if (wire === 5) this.take(4);
    else throw new Error('pbf: wire type ' + wire);
  }
}
