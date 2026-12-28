// The APK and the Pages workflow must give the same files identical pack IDs.
import { execFileSync } from 'node:child_process';
import { createHash, createPublicKey, sign } from 'node:crypto';
import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, sep } from 'node:path';
import { zipSync } from 'fflate';

const publish = process.argv.includes('--publish');
const dist = 'apps/web/dist';
const output = publish ? `${dist}/android-v1` : 'apps/android-web/app/build/webAssets';
if (!publish)
  execFileSync(process.execPath, ['apps/web/scripts/build.mts', '--release', '--no-config'], { stdio: 'inherit' });
rmSync(output, { recursive: true, force: true });
mkdirSync(output, { recursive: true });

const digest = (data) => createHash('sha256').update(data).digest('hex');
const keyId = readFileSync('apps/android-web/ota-key.sha256', 'utf8').trim();
const groups = new Map();
const independent = new Set([
  'bridges',
  'event-images',
  'explore',
  'landmarks3d',
  'map-places',
  'models',
  'mtb',
  'ski',
  'stations3d',
  'stop-images',
  'vehicles3d',
]);
const excluded = new Set(['android-v1', 'demo', 'demo.html', 'profile-website', 'scan-bench.html', 'config.js']);
for (const file of readdirSync(dist, { recursive: true, withFileTypes: true })) {
  if (!file.isFile()) continue;
  const name = relative(dist, join(file.parentPath, file.name)).split(sep).join('/');
  const dir = name.split('/')[0];
  // (the engine in the browser is for the website)
  if (
    excluded.has(dir) ||
    /^kante-[0-9a-f]+\.wasm$/.test(name) ||
    name.endsWith('.map') ||
    name.startsWith('pages/scan-bench-')
  )
    continue;
  const group = independent.has(dir) || /^(ort|three|maplibre)-[0-9a-f]+$/.test(dir) ? dir : 'app';
  if (!groups.has(group)) groups.set(group, []);
  groups.get(group).push(name);
}
groups.get('app').push('android-bridge.js');
const inventory = {};
for (const [group, names] of groups) {
  const files = Object.create(null);
  for (const name of names.sort()) {
    let data = readFileSync(
      name === 'android-bridge.js' ? 'apps/android-web/web-extra/android-bridge.js' : join(dist, name),
    );
    if (name === 'index.html') {
      if (!data.includes('<head>')) throw new Error('Missing head in web release');
      data = Buffer.from(data.toString().replace('<head>', '<head><script src="android-bridge.js"></script>'));
    }
    files[name] = data;
    if (!publish) {
      const path = join(output, 'public', name);
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, data);
    }
  }
  // Use local calendar fields for ZIP's timezone-free timestamps, including on CI.
  const bytes = zipSync(files, { level: 6, mtime: new Date(2000, 0, 1) });
  const hash = digest(bytes);
  inventory[hash] = names;
  console.log(group, names.length, bytes.length);
  if (publish) writeFileSync(join(output, hash + '.zip'), bytes);
}

if (publish) {
  const secret = process.env.SANTIAGO_OTA_KEY;
  const key = createPublicKey(secret).export({ format: 'der', type: 'spki' });
  if (digest(key) !== keyId) throw new Error('Unexpected OTA signer');
  const payload = Buffer.from(JSON.stringify({ format: 1, version: Date.now(), packs: Object.keys(inventory).sort() }));
  writeFileSync(
    join(output, 'latest.json'),
    JSON.stringify({
      key: key.toString('base64'),
      payload: payload.toString('base64'),
      signature: sign('sha256', payload, secret).toString('base64'),
    }),
  );
} else {
  writeFileSync(join(output, 'bundled.json'), JSON.stringify({ version: Date.now(), keyId, inventory }));
}
