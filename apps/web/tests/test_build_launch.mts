// The files index.html loads before main runs (apps/web/scripts/build.mts): the release for GitHub Pages (--no-config) names
// no config.js (it is not published, so the tag would be a 404 on every start); any other build keeps it, so a
// config.js of one's own works with `npm run dev` and in an app package. The stations' two index scripts are named by
// their content (the service worker answers those from its cache, apps/web/src/sw/sw.ts), by the pattern the worker knows them
// by (apps/web/src/sw/names.ts), and the files under their old names stay published. Offline; exit code 1 on any failure.
//
//   node apps/web/tests/test_build_launch.mts
import crypto from 'node:crypto';
import fs from 'node:fs';
import { isDeepStrictEqual } from 'node:util';
import { makeScripts, published, sportStyles, stationModelFile } from '../scripts/build.mts';
import { STATION_INDEX } from '../src/sw/names.ts';
import { check, finish } from './test-util.mts';

const text = (c: string | Uint8Array) => (typeof c === 'string' ? c : Buffer.from(c).toString('utf8'));
const scriptSrcs = (html: string) => [...html.matchAll(/<script\b[^>]*\ssrc="([^"]+)"/g)].map((m) => m[1]);
/** The name by content the build gives a file: <name>-<the first 10 hex digits of the SHA-256 of its bytes>.js */
const named = (name: string, from: string) =>
  `${name}-${crypto.createHash('sha256').update(fs.readFileSync(from)).digest('hex').slice(0, 10)}.js`;
const INDEX = named('station-index', 'data/stations3d/index.js'),
  LAYOUTS = named('station-layout-index', 'data/stations3d/layouts/index.js');

for (const [what, release, config] of [
  ['release for GitHub Pages (--no-config)', true, false],
  ['release', true, true],
  ['local build', false, true],
] as const) {
  console.log(what);
  const made = await makeScripts(release, config);
  const files = new Map(made.map((m) => [m.file, m.content]));
  const html = text(files.get('index.html')!);
  const srcs = scriptSrcs(html);

  const hasConfig = srcs.includes('config.js');
  check(
    config ? hasConfig : !hasConfig,
    config ? 'config.js script kept (a config.js of its own works)' : 'no config.js script (none is published)',
  );

  check(srcs.includes(INDEX), `the stations' index is named by the SHA-256 of its bytes (${INDEX})`);
  check(srcs.includes(LAYOUTS), `the layouts' index is named so too (${LAYOUTS})`);
  check(
    STATION_INDEX.test(INDEX) && STATION_INDEX.test(LAYOUTS) && STATION_INDEX.test('/app/' + INDEX),
    'the service worker knows both names (apps/web/src/sw/names.ts STATION_INDEX)',
  );
  check(
    !srcs.includes('stations3d/index.js') && !srcs.includes('stations3d/layouts/index.js'),
    'no script names an index by its old address',
  );
  check(
    files.has(INDEX) && Buffer.from(files.get(INDEX)!).equals(fs.readFileSync('data/stations3d/index.js')),
    'that file is made, the bytes of stations3d/index.js',
  );
  check(
    files.has(LAYOUTS) && Buffer.from(files.get(LAYOUTS)!).equals(fs.readFileSync('data/stations3d/layouts/index.js')),
    'that file is made, the bytes of stations3d/layouts/index.js',
  );
  const set = new Set(files.keys());
  check(
    published('stations3d/index.js', set) && published('stations3d/layouts/index.js', set),
    'the files under their old names are still published (a page of the deploy before)',
  );
  // a data-only deploy may remove them under a page cached before: it reloads (apps/web/src/inline/updated.ts)
  const tags = [...html.matchAll(/<script\b[^>]*>/g)]
    .map((m) => m[0])
    .filter((t) => t.includes(INDEX) || t.includes(LAYOUTS));
  check(
    tags.length === 2 && tags.every((t) => t.includes('onerror="scriptFailed(this.src)"')),
    'both reload the page when they are gone (scriptFailed)',
  );
  // the page loads them before its module, in the order it always did
  const at = (s: string) => srcs.indexOf(s);
  check(
    at(LAYOUTS) > -1 && at(LAYOUTS) < at(INDEX) && at(INDEX) < srcs.findIndex((s) => /^main-/.test(s)),
    'loaded before main, layouts first',
  );
}

for (const sport of ['ski', 'mtb'] as const) {
  const css = sportStyles(sport);
  check(
    published(`${sport}.css`, new Set()) &&
      css.includes(`.${sport}-panel.open`) &&
      css.includes(`var(--${sport}-panel-h,`) &&
      css.includes(sport === 'ski' ? '.ski-dot.novice' : '.mtb-dot.s0'),
    `${sport}.css contains both the route panel and the sport's own trail grades`,
  );
}

console.log('station models as published (stations3d/<key>.js)');
const model = (js: string) =>
  JSON.parse(js.slice(js.indexOf(' = {"key"') + 3).replace(/;\s*$/, '')) as Record<string, unknown>;
const keys = fs
  .readdirSync('data/stations3d')
  .filter((f) => /^[\w-]+\.js$/.test(f) && !/^(_fixture|index|solid-index)\./.test(f));
const wrong = keys.filter((f) => {
  const js = fs.readFileSync(`data/stations3d/${f}`, 'utf8'),
    { shell, shellMesh, ...rest } = model(js);
  return !shell || !isDeepStrictEqual(model(stationModelFile(js)), rest);
});
check(
  keys.length > 200 && !wrong.length,
  `all ${keys.length} are the repo's without shell and shellMesh, every other value kept${wrong.length ? ': not ' + wrong.join(', ') : ''}`,
);

finish();
