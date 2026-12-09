// Tests for Scan's reference-photo thumbnails (stop-images/thumbs/, made by tools/stop_thumbs.py): every photo Scan
// would load from a host other than Commons has a copy of ours, each copy a ref names is there and is a small WebP,
// no copy is left over, and all of them together stay small. Offline; exit code 1 on any failure.
//
//   node tools/test_stop_thumbs.mts
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DIR = path.join(ROOT, 'stop-images'), THUMBS = path.join(DIR, 'thumbs');

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// every photo of every tile (StopImagesPhoto in src/types/stopvision.d.ts)
type Photo = [src: string, prov: string, edge: number | null, heading: number | null, ref: string, credit: string, licence: string, fingerprint: string];
const photos: Photo[] = [];
for (const f of fs.readdirSync(path.join(DIR, 'p')).filter((f) => f.endsWith('.js'))) {
  for (const m of fs.readFileSync(path.join(DIR, 'p', f), 'utf8').matchAll(/^STOP_IMAGES_TILE\("[\d_]+",(.*)\);$/gm)) {
    const tile = JSON.parse(m[1]) as { s?: Record<string, Photo[]> };
    for (const refs of Object.values(tile.s || {})) photos.push(...refs);
  }
}
check(photos.length > 50000, `the tiles' photos (${photos.length})`);

const OWN = /^t:([0-9a-f]{16}):(.*)$/;
const own = photos.filter((p) => OWN.test(p[4]));
const named = new Set(own.map((p) => OWN.exec(p[4])![1]));
const files = fs.existsSync(THUMBS) ? fs.readdirSync(THUMBS) : [];
check(own.length > 2000, `photos with a copy of ours (${own.length}, ${named.size} copies)`);

// what Scan would load from elsewhere: refLinks() in src/stopvision.ts
const hostOf = (ref: string) => {
  const orig = OWN.exec(ref)?.[2] ?? ref;
  if (OWN.test(ref) || orig.startsWith('m:')) return null; // ours; Mapillary: a page link only
  if (orig.startsWith('c:')) return 'upload.wikimedia.org';
  try { return new URL(orig.slice(2)).hostname; } catch { return '?'; }
};
const hosts = new Map<string, number>();
for (const p of photos) { const h = hostOf(p[4]); if (h) hosts.set(h, (hosts.get(h) || 0) + 1); }
check([...hosts.keys()].every((h) => h === 'upload.wikimedia.org'),
  `pictures loaded from other hosts: only Commons (${[...hosts].map(([h, n]) => `${h} ${n}`).join(', ')})`);
check(!photos.some((p) => p[1] === 'sbb'), 'no SBB photos (no longer a source)');
check(own.every((p) => /^(p|u):https:\/\//.test(OWN.exec(p[4])![2])), 'a copy keeps the photo\'s own ref (its page link)');
check(own.every((p) => /^(CC[- ]BY(-SA)?|CC0|Public domain)/i.test(p[6]) && p[5].length > 0), 'a copy only under a licence that allows it, with its credit');

check([...named].every((h) => files.includes(`${h}.webp`)), 'every copy a ref names is there');
check(files.every((f) => /^[0-9a-f]{16}\.webp$/.test(f) && named.has(f.slice(0, 16))), `no other files (${files.length})`);
let bytes = 0, largest = 0, webp = true;
for (const f of files) {
  const b = fs.readFileSync(path.join(THUMBS, f));
  bytes += b.length;
  largest = Math.max(largest, b.length);
  if (b.toString('latin1', 0, 4) !== 'RIFF' || b.toString('latin1', 8, 12) !== 'WEBP') webp = false;
}
check(webp, 'all are WebP');
check(largest < 12_000, `each small (largest ${(largest / 1000).toFixed(1)} kB)`);
check(bytes < 30e6, `all together under 30 MB (${(bytes / 1e6).toFixed(2)} MB)`);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
