#!/usr/bin/env node
// Repacks a gzipped PLF2 platforms.bin into PLF3:
// - Compact binary core header (no 145 KB JSON parse at launch, precomputed platform keys)
// - Separately compressed trailing detail JSON (sectors + tramMarks: never decompressed at launch)
// Usage: node ios/scripts/pack-platforms.mjs <input-plf2.bin> <output-plf3.bin>
import { readFileSync, writeFileSync } from 'node:fs';
import { gunzipSync, deflateRawSync } from 'node:zlib';

const [inPath, outPath] = process.argv.slice(2);
if (!inPath || !outPath) {
  console.error('Usage: node ios/scripts/pack-platforms.mjs <in> <out>');
  process.exit(1);
}

function platformKey(p) {
  let s = (p || '').toUpperCase().replace(/^(?:GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/, '').trim();
  const m = s.match(/^[0-9]+/);
  if (m) return m[0];
  return s.replace(/[^0-9A-Z]/g, '');
}

const rawInput = readFileSync(inPath);
if (rawInput.subarray(0, 4).toString('ascii') === 'PLF3') {
  if (inPath !== outPath) writeFileSync(outPath, rawInput);
  console.log(`Already PLF3 (${rawInput.length} bytes)`);
  process.exit(0);
}

const plf2 = gunzipSync(rawInput);
if (plf2.subarray(0, 4).toString('ascii') !== 'PLF2') {
  throw new Error('Input is not gzipped PLF2');
}
const headLen = plf2.readUInt32LE(4);
const headJson = JSON.parse(plf2.subarray(8, 8 + headLen).toString('utf8'));
const colOffset = 8 + headLen;
const sizes = headJson.sizes;
if (!Array.isArray(sizes) || sizes.length !== 8) throw new Error('Invalid sizes');

const cols = [];
let at = colOffset;
for (const sz of sizes) {
  cols.push(plf2.subarray(at, at + sz));
  at += sz;
}
if (at !== plf2.length) throw new Error('Column sizes do not match PLF2 length');

// Count stops & edges
let stopCount = 1;
for (let i = 0; i < cols[0].length; i++) if (cols[0][i] === 0x0a) stopCount++;
const edgeCount = cols[5].length;

// Encode binary core header
const chunks = [];
function pushU16(v) { const b = Buffer.allocUnsafe(2); b.writeUInt16LE(v, 0); chunks.push(b); }
function pushI16(v) { const b = Buffer.allocUnsafe(2); b.writeInt16LE(v, 0); chunks.push(b); }
function pushU32(v) { const b = Buffer.allocUnsafe(4); b.writeUInt32LE(v, 0); chunks.push(b); }

const dateBuf = Buffer.from(headJson.date || '', 'utf8');
pushU16(dateBuf.length);
chunks.push(dateBuf);
pushU32(stopCount);
pushU32(edgeCount);

const refs = headJson.refs || [];
pushU16(refs.length);
for (const r of refs) {
  const rb = Buffer.from(r, 'utf8');
  const kb = Buffer.from(platformKey(r), 'utf8');
  pushU16(rb.length);
  chunks.push(rb);
  pushU16(kb.length);
  chunks.push(kb);
}

const levels = (headJson.levels || []).filter((x) => Array.isArray(x) && x.length === 2);
pushU32(levels.length);
for (const [edgeIdx, lvl] of levels) {
  pushU32(edgeIdx);
  pushI16(lvl);
}

for (const sz of sizes) pushU32(sz);
for (const c of cols) chunks.push(c);

const coreRaw = Buffer.concat(chunks);
const coreDeflate = deflateRawSync(coreRaw, { level: 9 });

const detailObj = {};
if (headJson.sectors) detailObj.sectors = headJson.sectors;
if (headJson.tramMarks) detailObj.tramMarks = headJson.tramMarks;
const detailRaw = Buffer.from(JSON.stringify(detailObj), 'utf8');
const detailDeflate = deflateRawSync(detailRaw, { level: 9 });

const header = Buffer.allocUnsafe(20);
header.write('PLF3', 0, 'ascii');
header.writeUInt32LE(coreRaw.length, 4);
header.writeUInt32LE(coreDeflate.length, 8);
header.writeUInt32LE(detailRaw.length, 12);
header.writeUInt32LE(detailDeflate.length, 16);

const out = Buffer.concat([header, coreDeflate, detailDeflate]);
writeFileSync(outPath, out);
console.log(`PLF2 gz=${rawInput.length} B → PLF3=${out.length} B (core=${coreDeflate.length} B raw=${coreRaw.length} B, detail=${detailDeflate.length} B raw=${detailRaw.length} B, stops=${stopCount}, edges=${edgeCount})`);
