// Package one release build. The web activity and native screens read the same
// station, place, terrain, language and camera assets from the installed APK.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const android = fileURLToPath(new URL('../', import.meta.url));
const root = path.resolve(android, '..');
const dist = path.join(root, 'dist');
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
  filter: source => {
    const name = path.relative(dist, source).replaceAll('\\', '/');
    return !name.endsWith('.map') && !/^(demo|profile-website|demo\.html|scan-bench\.html)$/.test(name)
      && !/^pages\/scan-bench-/.test(name) && !/^stations3d\/layouts\/\d{5}\.json$/.test(name)
      && !['stations3d/_fixture.js', 'stations3d/SCHEMA.md', 'config.js'].includes(name);
  },
});
fs.copyFileSync(path.join(android, 'web-extra/android-bridge.js'), path.join(output, 'android-bridge.js'));
fs.writeFileSync(path.join(output, 'index.html'), html.replace('<head>', '<head><script src="android-bridge.js"></script>'));
fs.writeFileSync(path.join(output, 'config.js'), "window.APP_CONFIG = { appUrl: 'https://justmycode37.github.io/Santiago-de-Claude/' };\n");
fs.writeFileSync(path.join(output, 'version.js'), 'window.BUILD = ' +
  JSON.stringify({ commit, committed, repo: 'justmycode37/Santiago-de-Claude' }) + ';\n');
const source = fs.readFileSync(path.join(root, 'src/line-color-data.ts'), 'utf8');
const colors = JSON.parse(source.slice(source.indexOf(' = {') + 3).trim().replace(/,\s*};$/, '}'));
fs.writeFileSync(path.join(assets, 'line-colors.json'), JSON.stringify(colors));
console.log('Prepared Android assets from ' + commit.slice(0, 8));
