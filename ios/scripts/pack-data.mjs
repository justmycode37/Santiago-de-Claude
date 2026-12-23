#!/usr/bin/env node
// Packs bundled JSON/text data into compact binary files for the iOS app bundle
// (original source JSON/text files stay untouched in git for tests and scripts).
// Usage: node ios/scripts/pack-data.mjs
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateRawSync } from 'node:zlib';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const dataDir = join(root, 'ios', 'Santiago', 'Resources', 'Data');

function wrapDeflate(magic, rawBuf) {
  const z = deflateRawSync(rawBuf, { level: 9 });
  const hdr = Buffer.allocUnsafe(8);
  hdr.write(magic, 0, 'ascii');
  hdr.writeUInt32LE(rawBuf.length, 4);
  return Buffer.concat([hdr, z]);
}

// --- Europe/Zurich civil -> UTC unix seconds (exact IANA EU/Swiss DST rule, 1981-2099) ---
function isLeap(y) { return (y % 4 === 0 && y % 100 !== 0) || (y % 400 === 0); }
function daysInMonth(y, m) {
  return [0, 31, isLeap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m];
}
function lastSundayOfMonth(y, m) {
  const last = daysInMonth(y, m);
  const dow = new Date(Date.UTC(y, m - 1, last)).getUTCDay(); // 0 = Sun
  return last - dow;
}
function zurichMoment(y, mo, d, h, min) {
  if (mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo) || h < 0 || h >= 24 || min < 0 || min >= 60) return null;
  const marSun = lastSundayOfMonth(y, 3);
  const octSun = lastSundayOfMonth(y, 10);
  const dstStart = Date.UTC(y, 2, marSun, 1, 0, 0) / 1000; // 01:00 UTC = 02:00 CET -> 03:00 CEST
  const dstEnd = Date.UTC(y, 9, octSun, 1, 0, 0) / 1000;   // 01:00 UTC = 03:00 CEST -> 02:00 CET
  const naive = Date.UTC(y, mo - 1, d, h, min, 0) / 1000;
  // Try CEST (+7200) first if inside DST window
  const asCest = naive - 7200;
  if (asCest >= dstStart && asCest < dstEnd) return asCest;
  return naive - 3600;
}

const ENG_MONTHS = { Jan: 1, Feb: 2, Mar: 3, Apr: 4, May: 5, Jun: 6, Jul: 7, Aug: 8, Sep: 9, Oct: 10, Nov: 11, Dec: 12 };
const EVENT_KINDS = ['language', 'food', 'legal', 'jobs', 'workshop', 'community', 'sport', 'kids', 'health'];

function parseEventDates(when, through) {
  let start = null;
  let over = null;
  const m = when.match(/^(\d{1,2}) ([A-Z][a-z]{2}) (\d{4}) · (\d{1,2}):(\d{2})/);
  if (m && ENG_MONTHS[m[2]]) {
    const d = +m[1], mo = ENG_MONTHS[m[2]], y = +m[3], h = +m[4], min = +m[5];
    start = zurichMoment(y, mo, d, h, min);
    if (start !== null) {
      const rest = when.slice(m[0].length);
      if (/^(?:\s*[–-]\s*\d{1,2}:\d{2})?(?: Uhr)?$/.test(rest)) {
        const fm = rest.match(/^\s*[–-]\s*(\d{1,2}):(\d{2})(?: Uhr)?$/);
        if (fm) {
          const eh = +fm[1], emin = +fm[2];
          let fin = zurichMoment(y, mo, d, eh, emin);
          if (fin !== null) {
            if (fin <= start) {
              // next day at eh:emin in Zurich
              const next = new Date(Date.UTC(y, mo - 1, d + 1));
              fin = zurichMoment(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate(), eh, emin);
            }
            over = fin;
          }
        }
        if (over === null) {
          const next = new Date(Date.UTC(y, mo - 1, d + 1));
          over = zurichMoment(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate(), 0, 0);
        }
      }
    }
  }
  let end = over;
  if (through) {
    const ms = Date.parse(through);
    if (!Number.isNaN(ms)) end = ms / 1000;
  }
  return { start, end };
}

// 1. Community events -> CEV1 (string-interned binary + precomputed start/end unix timestamps)
function packEvents() {
  const srcPath = join(dataDir, 'Events', 'community-events.json');
  const dstPath = join(dataDir, 'Events', 'community-events.bin');
  const raw = readFileSync(srcPath);
  const events = JSON.parse(raw.toString('utf8'));

  const strMap = new Map();
  const strings = [];
  function intern(s) {
    if (s == null) return 0xFFFFFFFF;
    let id = strMap.get(s);
    if (id === undefined) { id = strings.length; strMap.set(s, id); strings.push(s); }
    return id;
  }

  const records = events.map((e) => {
    const cat = EVENT_KINDS.indexOf(e.cat);
    if (cat < 0) throw new Error(`Unknown EventKind: ${e.cat}`);
    const { start, end } = parseEventDates(e.when, e.through);
    return {
      id: intern(e.id),
      cat,
      title: intern(e.title),
      lat: e.lat,
      lon: e.lon,
      city: intern(e.city),
      venue: intern(e.venue),
      when: intern(e.when),
      through: intern(e.through ?? null),
      cost: intern(e.cost),
      attendance: intern(e.attendance),
      about: intern(e.about),
      audience: intern(e.audience),
      tags: (e.tags || []).map(intern),
      url: intern(e.url),
      image: intern(e.image ?? null),
      areaOnly: e.areaOnly === true ? 1 : (e.areaOnly === false ? 2 : 0),
      start,
      end,
    };
  });

  const chunks = [];
  function pushU8(v) { chunks.push(Buffer.from([v & 0xFF])); }
  function pushU32(v) { const b = Buffer.allocUnsafe(4); b.writeUInt32LE(v >>> 0, 0); chunks.push(b); }
  function pushF64(v) { const b = Buffer.allocUnsafe(8); b.writeDoubleLE(v, 0); chunks.push(b); }

  pushU32(strings.length);
  for (const s of strings) {
    const sb = Buffer.from(s, 'utf8');
    pushU32(sb.length);
    chunks.push(sb);
  }
  pushU32(records.length);
  for (const r of records) {
    let flags = r.areaOnly & 3; // bits 0..1: 0=nil, 1=true, 2=false
    if (r.start !== null) flags |= 4;
    if (r.end !== null) flags |= 8;
    pushU8(r.cat);
    pushU8(flags);
    pushU8(r.tags.length);
    pushU32(r.id);
    pushU32(r.title);
    pushF64(r.lat);
    pushF64(r.lon);
    pushU32(r.city);
    pushU32(r.venue);
    pushU32(r.when);
    pushU32(r.through);
    pushU32(r.cost);
    pushU32(r.attendance);
    pushU32(r.about);
    pushU32(r.audience);
    pushU32(r.url);
    pushU32(r.image);
    for (const t of r.tags) pushU32(t);
    if (r.start !== null) pushF64(r.start);
    if (r.end !== null) pushF64(r.end);
  }

  const out = wrapDeflate('CEV1', Buffer.concat(chunks));
  writeFileSync(dstPath, out);
  console.log(`community-events: ${raw.length} B → ${out.length} B (${events.length} events, ${strings.length} unique strings)`);
}

// 2. Journey shelter -> SHL1 (deflate-compressed packed shelter string)
function packShelter() {
  const srcPath = join(dataDir, 'Journey', 'journey-shelter.json');
  const dstPath = join(dataDir, 'Journey', 'journey-shelter.bin');
  const raw = readFileSync(srcPath);
  const obj = JSON.parse(raw.toString('utf8'));
  const packed = Buffer.from(obj.s, 'utf8');
  const out = wrapDeflate('SHL1', packed);
  writeFileSync(dstPath, out);
  console.log(`journey-shelter: ${raw.length} B → ${out.length} B`);
}

// 3. Journey line colors -> LNC1 (deflate-compressed JSON)
function packLineColors() {
  const srcPath = join(dataDir, 'Journey', 'journey-line-colors.json');
  const dstPath = join(dataDir, 'Journey', 'journey-line-colors.bin');
  const raw = readFileSync(srcPath);
  const out = wrapDeflate('LNC1', raw);
  writeFileSync(dstPath, out);
  console.log(`journey-line-colors: ${raw.length} B → ${out.length} B`);
}

// 4. App strings -> STR1 (deflate-compressed JSON)
function packAppStrings() {
  const srcPath = join(dataDir, 'Strings', 'app-strings.json');
  const dstPath = join(dataDir, 'Strings', 'app-strings.bin');
  const raw = readFileSync(srcPath);
  const out = wrapDeflate('STR1', raw);
  writeFileSync(dstPath, out);
  console.log(`app-strings: ${raw.length} B → ${out.length} B`);
}

// 5. Rail tunnels -> RTN1 (deflate-compressed text)
function packTunnels() {
  const srcPath = join(dataDir, 'Map', 'rail-tunnels.txt');
  const dstPath = join(dataDir, 'Map', 'rail-tunnels.bin');
  const raw = readFileSync(srcPath);
  const out = wrapDeflate('RTN1', raw);
  writeFileSync(dstPath, out);
  console.log(`rail-tunnels: ${raw.length} B → ${out.length} B`);
}

packEvents();
packShelter();
packLineColors();
packAppStrings();
packTunnels();
