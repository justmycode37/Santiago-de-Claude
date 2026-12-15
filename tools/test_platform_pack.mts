// Tests for platforms.bin (src/platform-pack.ts): every stop and edge of platforms.js comes back from it as it went
// in, the same data always gives the same file, and a file of another format is not read. Offline; exit code 1 on any
// failure.
//
//   node tools/test_platform_pack.mts
import fs from 'node:fs';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { packPlatforms, stopMode, stopName, unpackPlatforms } from '../src/platform-pack.ts';
import { platformsBin } from '../scripts/build.mts';
import { gunzip } from '../src/inflate.ts';
import { PlatformIndex } from '../src/platform-index.ts';
import { platformKey } from '../src/util.ts';
import { isDeepStrictEqual } from 'node:util';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
vm.runInNewContext(fs.readFileSync(new URL('../platforms.js', import.meta.url), 'utf8'), sandbox);
const data = sandbox.window.PLATFORM_DATA!;

console.log('platforms.js, packed and read again');
const packed = packPlatforms(data);
const pack = unpackPlatforms(packed)!;
check(!!pack, 'the file is read');
const stops = Object.entries(data.stops);
check(pack.uic.length === stops.length, `as many stops (${stops.length})`);
let wrong = 0, edges = 0;
stops.forEach(([id, [name, mode, es]], s) => {
  if (String(pack.uic[s]) !== id || stopName(pack, s) !== name || stopMode(pack, s) !== mode || pack.first[s + 1] - pack.first[s] !== es.length) {
    if (wrong++ < 5) console.log('   ', id, name, '→', pack.uic[s], stopName(pack, s));
    return;
  }
  es.forEach(([x, y, ref = '', bearing = null, level = null], i) => {
    const e = pack.first[s] + i;
    edges++;
    const b = pack.bearing[e] < 0 ? null : pack.bearing[e];
    if (pack.x[e] !== x || pack.y[e] !== y || pack.refNames[pack.ref[e]] !== (ref || '') || b !== bearing || (pack.level.get(e) ?? null) !== level) {
      if (wrong++ < 5) console.log('   ', id, i, [x, y, ref, bearing, level], '→', [pack.x[e], pack.y[e], pack.refNames[pack.ref[e]], b, pack.level.get(e)]);
    }
  });
});
check(!wrong, `every stop and edge the same, in the same order (${edges} edges; ${wrong} differ)`);
check(pack.first[stops.length] === edges, 'no edges beyond');
check(pack.date === data.date, 'the date');
check(JSON.stringify(pack.sectors) === JSON.stringify(data.sectors), 'the sectors');
check(JSON.stringify(pack.tramMarks) === JSON.stringify(data.tramMarks), 'the tram stop marks');

console.log('PLATFORMS (src/platform-index.ts), against a Map made from platforms.js as the page made it before');
{
  const MODES: Record<string, string> = { t: 'train', m: 'tram', b: 'bus', s: 'boat', c: 'cable' };
  const before = new Map(Object.entries(data.stops).map(([id, [name, m, raw]]) => [id, { name, mode: MODES[m] || 'bus',
    // (Array.from: arrays of this realm, not of platforms.js's sandbox, so the comparison is of the contents)
    edges: Array.from(raw, ([x, y, ref = '', bearing = null, level = null, src]) => ({ ref: ref || '', key: platformKey(ref), bearing, recordedBearing: bearing != null && !src, level, ll: [x / 1e5, y / 1e5] })) }]));
  const index = new PlatformIndex();
  check(index.size === 0 && index.get('8507000') === undefined && [...index].length === 0, 'empty before the data has come');
  index.load(pack);
  check(index.size === before.size, `as many stops (${index.size})`);
  const keys = [...index].map(([id]) => id);
  check(isDeepStrictEqual(keys, [...before.keys()]), 'iterated in the same order');
  let differ = 0;
  for (const [id, st] of before) {
    const got = index.get(id)!;
    if (!index.has(id) || got.name !== st.name || got.mode !== st.mode || !isDeepStrictEqual(got.edges, st.edges)) differ++;
  }
  check(!differ, `every stop by its number: the same name, mode and edges (${differ} differ)`);
  const bern = index.get('8507000')!;
  check(bern === index.get('8507000') && bern.edges === bern.edges, 'a stop and its edges are made once');
  check([...index].every(([id, st]) => st === index.get(id)), 'iterating gives the same objects');
  check(isDeepStrictEqual([...index].map(([id]) => id), keys), 'and in the same order after a whole pass');
  const fresh = new PlatformIndex();
  fresh.load(pack);
  const zug = fresh.get('8502204')!;
  check(isDeepStrictEqual({ ...zug }, { name: zug.name, mode: zug.mode, edges: zug.edges })
    && isDeepStrictEqual(JSON.parse(JSON.stringify(zug)), JSON.parse(JSON.stringify(before.get('8502204'))))
    && isDeepStrictEqual(structuredClone(zug).edges, zug.edges), 'a stop copies as a plain object does (spread, JSON, structuredClone)');
  zug.edges = [];
  check(fresh.get('8502204')!.edges.length === 0, 'and its edges can be set');
  check(['08507000', '8507000.0', ' 8507000', '', 'abc', '1', '99999999'].every((id) => !index.has(id) && index.get(id) === undefined),
    'only the numbers as written: nothing for "08507000", "8507000.0", unknown numbers');
}

console.log('small cases');
const tiny: PlatformData = { date: '2026-01-01', stops: {
  8500002: ['B', 'c', [[700000, 4600000]]],
  8500001: ['A, Süd', 'm', [[812345, 4712345, 'C', 0, -1.5], [812340, 4712350, '', 359, null, 'b'], [700001, 4600001, 'Gleis 7', null, 2]]],
} };
const t = unpackPlatforms(packPlatforms(tiny))!;
check([...t.uic].join() === '8500001,8500002' && [0, 1].map((s) => stopName(t, s)).join('|') === 'A, Süd|B' && t.nameAt.length === 3, 'stops in the order of their numbers, names with accents');
check([...t.x].join() === '812345,812340,700001,700000' && [...t.y].join() === '4712345,4712350,4600001,4600000', 'positions that go back and forth');
check([...t.bearing].join() === '0,359,-1,-1' && [...t.ref].map((r) => t.refNames[r]).join('|') === 'C||Gleis 7|', 'bearings and names');
check(t.level.get(0) === -1.5 && t.level.get(2) === 2 && !t.level.has(1), 'floors, also half ones');
check([...t.recorded].join() === '1,0,0,0', 'recorded north is distinct from an inferred or missing bearing');
check(!t.sectors && !t.tramMarks, 'no tables when platforms.js has none');

console.log('the file');
check(Buffer.from(packPlatforms(data)).equals(Buffer.from(packed)), 'the same data packs to the same bytes');
const zipped = platformsBin();
check(zipped.equals(platformsBin()), 'and zips to the same bytes');
check(zipped.length < 500_000, `platforms.bin is ${Math.round(zipped.length / 1024)} kB`);
const other = packed.slice();
other[3] = '1'.charCodeAt(0);
check(unpackPlatforms(other) === null, 'a file of another format is not read');
check(unpackPlatforms(new Uint8Array(3)) === null, 'nor a file too short to say');
check(unpackPlatforms(packed.subarray(0, packed.length - 1)) === null && unpackPlatforms(Uint8Array.from([...packed, 0])) === null,
  'nor one a byte short or long');
const bent = packed.slice();
bent[8] = 0x5b; // the head's first byte: no longer JSON
check(unpackPlatforms(bent) === null, 'nor one with a damaged head');

console.log('unzipped without DecompressionStream (src/inflate.ts)');
check(Buffer.from(gunzip(zipped)).equals(Buffer.from(packed)), 'platforms.bin');
const text = Buffer.from('Gleis 7, Gleis 7, Gleis 7 — Bern, Bahnhof; '.repeat(500) + Array.from({ length: 3000 }, (_, i) => (i * 7919) % 251).join());
for (const level of [0, 1, 6, 9]) check(Buffer.from(gunzip(zlib.gzipSync(text, { level }))).equals(text), `gzip level ${level} (stored, fixed and dynamic blocks)`);
check(Buffer.from(gunzip(zlib.gzipSync(Buffer.alloc(0)))).length === 0, 'an empty file');
let threw = false;
try { gunzip(Uint8Array.from([1, 2, 3])); } catch { threw = true; }
check(threw, 'not gzip: an error');
const fails = (gz: Uint8Array) => { try { gunzip(gz); return false; } catch { return true; } };
const flipped = Buffer.from(zipped);
flipped[flipped.length >> 1] ^= 0x10;
check(fails(zipped.subarray(0, zipped.length - 9)) && fails(flipped), 'cut short or damaged: an error (length and checksum)');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
