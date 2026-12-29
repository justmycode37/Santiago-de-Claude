export function gunzip(gz: Uint8Array): Uint8Array {
  if (gz[0] !== 0x1f || gz[1] !== 0x8b || gz[2] !== 8) throw new Error('not gzip');
  const f = gz[3],
    word = (i: number) => (gz[i] | (gz[i + 1] << 8) | (gz[i + 2] << 16) | (gz[i + 3] << 24)) >>> 0;
  let at = 10 + (f & 4 ? 2 + (gz[10] | (gz[11] << 8)) : 0);
  for (const bit of [8, 16]) if (f & bit) while (gz[at++]);
  const size = word(gz.length - 4),
    out = inflate(gz.subarray(at + (f & 2 ? 2 : 0), gz.length - 8), size);
  if (out.length !== size || crc32(out) !== word(gz.length - 8)) throw new Error('damaged gzip');
  return out;
}
let crcTable: Uint32Array | null = null;
function crc32(data: Uint8Array): number {
  crcTable ||= Uint32Array.from({ length: 256 }, (_, c) => {
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    return c >>> 0;
  });
  return (data.reduce((crc, b) => crcTable![(crc ^ b) & 0xff] ^ (crc >>> 8), 0xffffffff) ^ 0xffffffff) >>> 0;
}
type Tree = { counts: Uint16Array; symbols: Uint16Array };
function tree(lengths: Uint8Array): Tree {
  const counts = new Uint16Array(16),
    offs = new Uint16Array(16),
    symbols = new Uint16Array(lengths.length);
  for (const l of lengths) if (l) counts[l]++;
  for (let i = 1; i < 16; i++) offs[i] = offs[i - 1] + counts[i - 1];
  lengths.forEach((l, s) => {
    if (l) symbols[offs[l]++] = s;
  });
  return { counts, symbols };
}
const LENGTH_BASE = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
];
const DIST_BASE = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
  8193, 12289, 16385, 24577,
];
const CODE_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
export function inflate(src: Uint8Array, size: number): Uint8Array {
  const out = new Uint8Array(size);
  let pos = 0,
    bitBuf = 0,
    bitCount = 0,
    o = 0,
    last = 0;
  const bits = (n: number) => {
    while (bitCount < n) {
      if (pos >= src.length) throw new Error('gzip cut short');
      [bitBuf, bitCount] = [bitBuf | (src[pos++] << bitCount), bitCount + 8];
    }
    const v = bitBuf & ((1 << n) - 1);
    [bitBuf, bitCount] = [bitBuf >>> n, bitCount - n];
    return v;
  };
  const decode = (t: Tree) => {
    for (let sum = 0, cur = 0, len = 1; len <= 15; len++) {
      cur = 2 * cur + bits(1) - t.counts[len];
      sum += t.counts[len];
      if (cur < 0) return t.symbols[sum + cur];
    }
    throw new Error('bad code');
  };
  const fixedLit = tree(Uint8Array.from({ length: 288 }, (_, i) => (i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8))),
    fixedDist = tree(new Uint8Array(30).fill(5));
  while (!last) {
    last = bits(1);
    const type = bits(2);
    if (type === 0) {
      const len = src[pos] | (src[pos + 1] << 8);
      if (o + len > size || pos + 4 + len > src.length) throw new Error('damaged gzip');
      out.set(src.subarray(pos + 4, pos + 4 + len), o);
      [bitBuf, bitCount, pos, o] = [0, 0, pos + 4 + len, o + len];
      continue;
    }
    let lit = fixedLit,
      dist = fixedDist;
    if (type === 2) {
      const hlit = bits(5) + 257,
        hdist = bits(5) + 1,
        cl = new Uint8Array(19),
        lengths = new Uint8Array(hlit + hdist);
      for (let i = 0, hclen = bits(4) + 4; i < hclen; i++) cl[CODE_ORDER[i]] = bits(3);
      for (let ct = tree(cl), i = 0; i < hlit + hdist; ) {
        const sym = decode(ct);
        if (sym < 16) lengths[i++] = sym;
        else
          lengths.fill(
            sym === 16 ? lengths[i - 1] : 0,
            i,
            (i += sym === 16 ? 3 + bits(2) : sym === 17 ? 3 + bits(3) : 11 + bits(7)),
          );
      }
      [lit, dist] = [tree(lengths.subarray(0, hlit)), tree(lengths.subarray(hlit))];
    } else if (type !== 1) throw new Error('bad block');
    for (let sym; (sym = decode(lit)) !== 256; ) {
      if (o >= size) throw new Error('longer than gzip says');
      if (sym < 256) out[o++] = sym;
      else {
        const i = sym - 257,
          l = LENGTH_BASE[i] + bits(i < 8 || i === 28 ? 0 : (i - 4) >> 2),
          d = decode(dist),
          back = DIST_BASE[d] + bits(d < 4 ? 0 : (d - 2) >> 1);
        for (let k = 0; k < l; k++, o++) out[o] = out[o - back];
      }
    }
  }
  return out.subarray(0, o);
}
