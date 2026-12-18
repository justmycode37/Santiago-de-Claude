// The files index.html loads before main runs (scripts/build.mts): a release names no config.js (it is not published,
// so the tag would be a 404 on every start) and the stations' two index scripts by their content (the service worker
// answers those from its cache, src/sw/sw.ts); a local build keeps config.js, so a config.js of one's own works with
// `npm run dev`. Offline; exit code 1 on any failure.
//
//   node tools/test_build_launch.mts
import { makeScripts } from '../scripts/build.mts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const text = (c: string | Uint8Array) => (typeof c === 'string' ? c : Buffer.from(c).toString('utf8'));
const scriptSrcs = (html: string) => [...html.matchAll(/<script\b[^>]*\ssrc="([^"]+)"/g)].map((m) => m[1]);

for (const release of [true, false]) {
  console.log(release ? 'release' : 'local build');
  const made = makeScripts(release);
  const files = new Map(made.map((m) => [m.file, m.content]));
  const html = text(files.get('index.html')!);
  const srcs = scriptSrcs(html);

  const config = srcs.includes('config.js');
  check(release ? !config : config, release ? 'no config.js script (it is not published)' : 'config.js script kept (a local config.js works)');

  const index = srcs.find((s) => /^station-index-[0-9a-f]{10}\.js$/.test(s));
  const layouts = srcs.find((s) => /^station-layout-index-[0-9a-f]{10}\.js$/.test(s));
  check(!!index, `the stations' index is named by its content (${index})`);
  check(!!layouts, `the layouts' index is named by its content (${layouts})`);
  check(!srcs.includes('stations3d/index.js') && !srcs.includes('stations3d/layouts/index.js'), 'no script names an index by its old address');
  check(!!index && files.has(index) && text(files.get(index)!).includes('window.STATION3D_INDEX'), 'that file is made, with the index in it');
  check(!!layouts && files.has(layouts) && text(files.get(layouts)!).includes('window.STATION_LAYOUT_IDS'), 'that file is made, with the ids in it');
  // the page loads them before its module, in the order it always did
  const at = (s?: string) => (s ? srcs.indexOf(s) : -1);
  check(at(layouts) > -1 && at(layouts) < at(index) && at(index) < srcs.findIndex((s) => /^main-/.test(s)), 'loaded before main, layouts first');
  // another build of the same files: the same names
  const again = scriptSrcs(text(makeScripts(release).find((m) => m.file === 'index.html')!.content));
  check(again.includes(index!) && again.includes(layouts!), 'the same files, the same names');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
