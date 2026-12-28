// Where everything goes: the one table of the move. First match counts. (old path) → new path, or null: not in the tree any more.
const WEB_FILES = ['index.html', 'demo.html', 'scan-bench.html', 'station3d-solid.html', 'manifest.webmanifest', 'config.example.js', 'tsconfig.json'];
const EVENTS = ['bern-events.js', 'community-programmes.js', 'swiss-workshops.js'], STOPS = ['platforms.js', 'shelter.js'];
const TOP = ['.gitattributes', '.gitignore', 'AGENTS.md', 'README.md', 'package.json', 'package-lock.json'];
/** The folders of files that the apps show, as they are published by the website under these same names. */
export const DATA = ['bridges', 'event-images', 'explore', 'landmarks3d', 'map-places', 'models', 'mtb', 'ski', 'stations3d', 'stop-images', 'vehicles3d'];
/** [from, to]: a folder (with its slash) or a file. */
export const MOVES = [
  ['archive/', null], ['layout/', null], // (this script: read by nothing afterwards, in the history like the archive)
  ...WEB_FILES.map((f) => [f, `apps/web/${f}`]),
  ['src/i18n/', 'shared/i18n/'], ['src/', 'apps/web/src/'],
  ...['icons', 'demo', 'preview', 'profile-website'].map((d) => [`${d}/`, `apps/web/${d}/`]),
  ...['build.mts', 'dev.mts', 'models.mts', 'tsconfig.json'].map((f) => [`scripts/${f}`, `apps/web/scripts/${f}`]),
  ['scripts/', 'tools/'],
  ['tools/fixtures/', 'shared/fixtures/'],
  [/^tools\/(test_[^/]*\.(?:mts|json)|test-util\.mts)$/, 'apps/web/tests/$1'],
  ['ios/', 'apps/ios/'], ['android/', 'apps/android/'], ['android-web/', 'apps/android-web/'],
  ['kante/engine/', 'engine/rust/'], ['kante/', 'engine/'], ['livemap/measure/', 'engine/tools/measure/'],
  ...DATA.map((d) => [`${d}/`, `data/${d}/`]),
  ...EVENTS.map((f) => [f, `data/events/${f}`]), ...STOPS.map((f) => [f, `data/stops/${f}`]),
  ['data/station-buildings.json', 'data/map/station-buildings.json'], ['data/street-slopes.geojson', 'data/map/street-slopes.geojson'],
  ['data/', 'data/places/'],
  [/^([\w-]+\.css)$/, 'apps/web/styles/$1'],
  ...['tools/', 'deploy/', 'docs/', 'shared/', '.github/'].map((d) => [d, d]), ...TOP.map((f) => [f, f]),
];
/** Where an old file is now. Throws for one that the table does not know: decide it, do not guess. */
export function moved(file) {
  for (const [from, to] of MOVES) {
    if (from instanceof RegExp ? !from.test(file) : from.endsWith('/') ? !file.startsWith(from) : from !== file) continue;
    return to === null ? null : from instanceof RegExp ? file.replace(from, to) : to + file.slice(from.length);
  }
  throw new Error(`${file}: layout/map.mjs does not say where this goes`);
}
/** Folders whose files go to several places: where a mention of the folder itself points now. */
export const SPLIT = { 'src/': 'apps/web/src/', 'scripts/': 'tools/', 'tools/': 'tools/', 'kante/': 'engine/', 'kante/engine/': 'engine/rust/', 'data/': 'data/', 'data/ch/': 'data/places/ch/', 'livemap/': 'engine/tools/measure/' };
