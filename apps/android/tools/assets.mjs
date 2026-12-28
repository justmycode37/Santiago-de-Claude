// Package one release build. The web activity and native screens read the same
// station, place, terrain, language and camera assets from the installed APK.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { LINE_COLOR_DATA } from '../../web/src/line-color-data.ts';
import { bundleCommunity } from './community.mjs';
import { bundleStations } from './stations.mjs';
import { bundleTranslationKeys } from './translation-keys.mjs';
import { webValue } from './web-source.mjs';

const android = fileURLToPath(new URL('../', import.meta.url));
const root = path.resolve(android, '../..');
const dist = path.join(root, 'apps/web/dist');
const assets = path.join(android, 'app/build/santiagoAssets');
const output = path.join(assets, 'public');
const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' }).trim();
const html = fs.readFileSync(path.join(dist, 'index.html'), 'utf8');
if (!html.includes('<head>')) throw new Error('Expected the release index.html');
const commit = git('rev-parse', 'HEAD');
const committed = git('log', '-1', '--format=%cI');
fs.rmSync(assets, { recursive: true, force: true });
fs.mkdirSync(assets, { recursive: true });

fs.cpSync(dist, output, {
  recursive: true,
  filter: (source) => {
    const name = path.relative(dist, source).replaceAll('\\', '/');
    return (
      !name.endsWith('.map') &&
      !/^(demo|profile-website|demo\.html|scan-bench\.html)$/.test(name) &&
      !/^pages\/scan-bench-/.test(name) &&
      !/^stations3d\/layouts\/\d{5}\.json$/.test(name) &&
      !['stations3d/_fixture.js', 'stations3d/SCHEMA.md', 'config.js'].includes(name)
    );
  },
});
fs.copyFileSync(path.join(android, 'web-extra/android-bridge.js'), path.join(output, 'android-bridge.js'));
fs.writeFileSync(
  path.join(output, 'index.html'),
  html.replace('<head>', '<head><script src="android-bridge.js"></script>'),
);
// (the engine in the browser is for the website)
fs.writeFileSync(
  path.join(output, 'config.js'),
  "window.APP_CONFIG = { appUrl: 'https://justmycode37.github.io/Santiago-de-Claude/', kanteInBrowser: false };\n",
);
fs.writeFileSync(
  path.join(output, 'version.js'),
  'window.BUILD = ' + JSON.stringify({ commit, committed, repo: 'justmycode37/Santiago-de-Claude' }) + ';\n',
);
fs.writeFileSync(path.join(assets, 'line-colors.json'), JSON.stringify(LINE_COLOR_DATA));
const categories = webValue(root, 'apps/web/src/places.ts', 'CATEGORIES');
const languages = webValue(root, 'apps/web/src/translate.ts', 'LANGS');
fs.writeFileSync(
  path.join(assets, 'categories.json'),
  JSON.stringify(categories.map(({ label, words, tags, names }) => ({ label, words, tags, names: names?.source }))),
);
fs.writeFileSync(path.join(assets, 'languages.json'), JSON.stringify(languages));
bundleCommunity(root, assets);
bundleStations(root, output);
bundleTranslationKeys(root, assets);
// The app reads these names instead of calling AssetManager.list("public") (PublicAssets.kt).
// Keep last: the steps above can still add to public/.
fs.writeFileSync(path.join(assets, 'public-files.json'), JSON.stringify(fs.readdirSync(output).sort()));
console.log('Prepared Android assets from ' + commit.slice(0, 8));
