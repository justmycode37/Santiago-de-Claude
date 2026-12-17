// The build and `npm run dev` (scripts/): the dev server answers a bad request or a file that goes away while it is
// read without stopping, and the bundle's files are named by their content after MapLibre's folder is written in.
// Exit code 1 on any failure.
//
//   node tools/test_dev.mts
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { Readable } from 'node:stream';
import { serve } from '../scripts/dev.mts';
import { bundle } from '../scripts/build.mts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- the dev server (scripts/dev.mts serve())
const parent = fs.mkdtempSync(path.join(os.tmpdir(), 'dev-serve-')), dir = path.join(parent, 'dist');
fs.mkdirSync(dir);
fs.writeFileSync(path.join(dir, 'a.js'), 'let a = 1;\n');
// a folder next to it whose name starts with the same letters
fs.mkdirSync(path.join(parent, 'dist-other'));
fs.writeFileSync(path.join(parent, 'dist-other', 'secret.txt'), 'no\n');
const server = http.createServer(serve(dir));
await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
const port = (server.address() as { port: number }).port;
/** A request's status, or the error the connection ended with. */
const get = (p: string) => new Promise<number | string>((resolve) => {
  http.get({ host: '127.0.0.1', port, path: p, agent: false }, (res) => {
    res.resume();
    res.on('end', () => resolve(res.statusCode!));
    res.on('error', (e) => resolve(e.message));
  }).on('error', (e) => resolve(e.message));
});

check(await get('/a.js') === 200, 'a file: 200');
check(await get('/nothing.js') === 404, 'no file: 404');
check(await get('/%E0%A4%A') === 400, 'a path that does not decode: 400');
const nul = await get('/%00');
check(nul === 400 || nul === 404, `a path with a NUL byte: 400 or 404 (${nul})`);
check(await get('/a%00b.js') !== 200, 'a NUL byte inside a name: not served');
for (const p of ['/%2f..%2fdist-other%2fsecret.txt', '/%5c..%5cdist-other%5csecret.txt', '/..%2fdist-other%2fsecret.txt']) {
  const status = await get(p);
  check(status !== 200, `${p}: not served from outside the folder (${status})`);
}
check(await get('/a.js') === 200, 'and the server is still up');
// the file removed between its stat and its read (a rebuild of npm run dev): the response ends, the server stays up
const open = fs.createReadStream;
fs.createReadStream = (() => new Readable({ read() { this.destroy(Object.assign(new Error('ENOENT: gone'), { code: 'ENOENT' })); } })) as unknown as typeof fs.createReadStream;
const gone = await get('/a.js');
fs.createReadStream = open;
check(gone !== 200, `a file gone while it is read: not a whole answer (${gone})`);
check(await get('/a.js') === 200, 'and the server is still up');
server.close();
fs.rmSync(parent, { recursive: true, force: true });

// ---- the bundle's names (scripts/build.mts bundle()): MapLibre's folder is part of what names a file
const names = (maplibreDir: string) => bundle(false, new Map(), { lines: 'l.js', buildings: 'b.js', platforms: 'p.js', ppocr: 'o.js' }, {}, maplibreDir, new Set())
  .filter((m) => m.file.endsWith('.js')).map((m) => {
    const text = typeof m.content === 'string' ? m.content : Buffer.from(m.content).toString('utf8');
    return { file: m.file, maplibre: text.includes(`${maplibreDir}/maplibre-gl.mjs`) };
  });
const a = names('maplibre-0000000000'), again = names('maplibre-0000000000'), b = names('maplibre-1111111111');
const main = (files: typeof a) => files.find((f) => /^main-[^/]+\.js$/.test(f.file));
check(main(a)?.maplibre === true, `main-<hash>.js imports MapLibre from its folder (${main(a)?.file})`);
check(JSON.stringify(a) === JSON.stringify(again), 'the same inputs: the same names');
check(main(a)?.file !== main(b)?.file, `another MapLibre folder: another main-<hash>.js (${main(a)?.file}, ${main(b)?.file})`);
const before = new Set(a.map((f) => f.file));
check(b.filter((f) => f.maplibre).every((f) => !before.has(f.file)), 'every file naming the folder has a new name');
check(b.filter((f) => !f.maplibre).length > 0, 'some files do not name the folder');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
