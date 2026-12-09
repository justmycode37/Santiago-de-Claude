// Downloads the bench's photos (manifest.json) from Wikimedia Commons into tools/cache/scan-ocr-bench/images/: each the
// 1280 px wide thumbnail Commons renders (the original when it is smaller), checked against the SHA-256 in the manifest.
//
//   node tools/scan-ocr-bench/fetch.mts            # download what is missing, check everything
//   node tools/scan-ocr-bench/fetch.mts --record   # (when adding photos) write the SHA-256 of what was downloaded
//
// Wikimedia serves thumbnails only to clients that name a contact in their User-Agent (https://w.wiki/4wJS): put yours
// in $WIKIMEDIA_UA or on the first line of ~/.config/scan-ocr-bench/user-agent.txt, e.g. "ScanOcrBench/1.0 (you@example.org)".
// Without one, Commons answers 429 to most requests. The User-Agent is sent to Wikimedia only and never printed.
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const OUT = path.join(HERE, '..', 'cache', 'scan-ocr-bench', 'images');
const MANIFEST = path.join(HERE, 'manifest.json');
const record = process.argv.includes('--record');

function userAgent() {
  if (process.env.WIKIMEDIA_UA) return process.env.WIKIMEDIA_UA.trim();
  try { return fs.readFileSync(path.join(os.homedir(), '.config', 'scan-ocr-bench', 'user-agent.txt'), 'utf8').split('\n')[0].trim() || null; } catch (e) { return null; }
}
const ua = userAgent();
if (!ua) console.log('No Wikimedia User-Agent with a contact ($WIKIMEDIA_UA or ~/.config/scan-ocr-bench/user-agent.txt): expect refusals.');
const get = async (url: string) => {
  for (let i = 0; i < 4; i++) {
    const r = await fetch(url, { headers: { 'User-Agent': ua || 'ScanOcrBench/1.0' } });
    if (r.ok) return Buffer.from(await r.arrayBuffer());
    if (r.status !== 429 && r.status < 500) return r.status;
    await new Promise((res) => setTimeout(res, 10000 * (i + 1)));
  }
  return 429;
};

const manifest = JSON.parse(fs.readFileSync(MANIFEST, 'utf8')) as { photos: { id: string; commons: string; sha256?: string }[] };
fs.mkdirSync(OUT, { recursive: true });
let bad = 0, fetched = 0;
for (const p of manifest.photos) {
  const file = path.join(OUT, `${p.id}.jpg`);
  if (!fs.existsSync(file)) {
    const name = p.commons.split('/').pop()!;
    // Commons' standard thumbnail sizes include 1280 px; an original narrower than that has no such thumbnail
    let got = await get(`https://upload.wikimedia.org/wikipedia/commons/thumb/${p.commons}/1280px-${name}`);
    if (typeof got === 'number' && got !== 429) got = await get(`https://upload.wikimedia.org/wikipedia/commons/${p.commons}`);
    if (typeof got === 'number') { console.log(`${p.id}: HTTP ${got}`); bad++; continue; }
    fs.writeFileSync(file, got);
    fetched++;
    await new Promise((res) => setTimeout(res, 1000)); // one at a time, at Wikimedia's normal pace
  }
  const sum = crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
  if (record) p.sha256 = sum;
  else if (p.sha256 !== sum) { console.log(`${p.id}: SHA-256 differs (${p.commons})`); bad++; }
}
if (record) fs.writeFileSync(MANIFEST, JSON.stringify(manifest, null, 1) + '\n');
console.log(`${manifest.photos.length} photos, ${fetched} downloaded, ${bad} missing or different`);
process.exit(bad ? 1 : 0);
