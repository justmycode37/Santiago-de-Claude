// ---------- gunzip, for browsers without DecompressionStream ----------
// Safari before 16.4 cannot unzip a file the server sends as it is (platforms.bin, src/app/platforms.ts). This does it
// in JavaScript: DEFLATE (RFC 1951) inside gzip's frame (RFC 1952), with its length and checksum checked. Loaded only
// on such a browser.

/** The data inside a gzip file. Throws when it is not one, or it is cut short or damaged. */
export function gunzip(gz: Uint8Array): Uint8Array {
  if (gz[0] !== 0x1f || gz[1] !== 0x8b || gz[2] !== 8) throw new Error('not gzip');
  const flags = gz[3];
  let at = 10;
  if (flags & 4) at += 2 + (gz[at] | (gz[at + 1] << 8)); // extra field
  if (flags & 8) while (gz[at++]); // file name
  if (flags & 16) while (gz[at++]); // comment
  if (flags & 2) at += 2; // header checksum
  const word = (i: number) => (gz[i] | (gz[i + 1] << 8) | (gz[i + 2] << 16) | (gz[i + 3] << 24)) >>> 0;
  const size = word(gz.length - 4);
  const out = inflate(gz.subarray(at, gz.length - 8), size);
  if (out.length !== size || crc32(out) !== word(gz.length - 8)) throw new Error('damaged gzip');
  return out;
}

let crcTable: Uint32Array | null = null;
function crc32(data: Uint8Array): number {
  if (!crcTable) {
    crcTable = new Uint32Array(256);
    for (let n = 0; n < 256; n++) {
      let c = n;
      for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      crcTable[n] = c >>> 0;
    }
  }
  let crc = 0xffffffff;
  for (let i = 0; i < data.length; i++) crc = crcTable[(crc ^ data[i]) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

/** A Huffman code: how many codes of each length, and the symbols in the order of their codes. */
interface Tree { counts: Uint16Array; symbols: Uint16Array }
function tree(lengths: Uint8Array): Tree {
  const counts = new Uint16Array(16), offs = new Uint16Array(16), symbols = new Uint16Array(lengths.length);
  for (const l of lengths) counts[l]++;
  counts[0] = 0;
  for (let i = 1; i < 16; i++) offs[i] = offs[i - 1] + counts[i - 1];
  lengths.forEach((l, s) => { if (l) symbols[offs[l]++] = s; });
  return { counts, symbols };
}

const LENGTH_BASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
const LENGTH_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
const DIST_BASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577];
const DIST_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
const CODE_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

/** Raw DEFLATE data, unpacked into `size` bytes. */
export function inflate(src: Uint8Array, size: number): Uint8Array {
  const out = new Uint8Array(size);
  let pos = 0, bitBuf = 0, bitCount = 0, o = 0;
  const bits = (n: number) => {
    while (bitCount < n) {
      if (pos >= src.length) throw new Error('gzip cut short');
      bitBuf |= src[pos++] << bitCount; bitCount += 8;
    }
    const v = bitBuf & ((1 << n) - 1);
    bitBuf >>>= n; bitCount -= n;
    return v;
  };
  // canonical codes: the codes of one length follow on from those one bit shorter
  const decode = (t: Tree) => {
    let sum = 0, cur = 0, len = 0;
    do {
      cur = 2 * cur + bits(1);
      if (++len > 15) throw new Error('bad code');
      sum += t.counts[len];
      cur -= t.counts[len];
    } while (cur >= 0);
    return t.symbols[sum + cur];
  };
  const fixedLit = tree(Uint8Array.from({ length: 288 }, (_, i) => (i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8)));
  const fixedDist = tree(new Uint8Array(30).fill(5));
  let last = 0;
  while (!last) {
    last = bits(1);
    const type = bits(2);
    if (type === 0) {
      bitBuf = 0; bitCount = 0; // to the byte
      const len = src[pos] | (src[pos + 1] << 8);
      pos += 4;
      if (o + len > size || pos + len > src.length) throw new Error('damaged gzip');
      out.set(src.subarray(pos, pos + len), o);
      pos += len; o += len;
      continue;
    }
    let lit = fixedLit, dist = fixedDist;
    if (type === 2) {
      const hlit = bits(5) + 257, hdist = bits(5) + 1, hclen = bits(4) + 4;
      const codeLengths = new Uint8Array(19);
      for (let i = 0; i < hclen; i++) codeLengths[CODE_ORDER[i]] = bits(3);
      const codeTree = tree(codeLengths);
      const lengths = new Uint8Array(hlit + hdist);
      for (let i = 0; i < hlit + hdist;) {
        const sym = decode(codeTree);
        if (sym < 16) lengths[i++] = sym;
        else {
          const [prev, n] = sym === 16 ? [lengths[i - 1], 3 + bits(2)] : sym === 17 ? [0, 3 + bits(3)] : [0, 11 + bits(7)];
          lengths.fill(prev, i, i + n);
          i += n;
        }
      }
      lit = tree(lengths.subarray(0, hlit));
      dist = tree(lengths.subarray(hlit));
    } else if (type !== 1) throw new Error('bad block');
    for (;;) {
      const sym = decode(lit);
      if (o >= size && sym !== 256) throw new Error('longer than gzip says');
      if (sym < 256) out[o++] = sym;
      else if (sym === 256) break;
      else {
        const l = LENGTH_BASE[sym - 257] + bits(LENGTH_EXTRA[sym - 257]);
        const d = decode(dist), back = DIST_BASE[d] + bits(DIST_EXTRA[d]);
        for (let k = 0; k < l; k++, o++) out[o] = out[o - back];
      }
    }
  }
  return out.subarray(0, o);
}
