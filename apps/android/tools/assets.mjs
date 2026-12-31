// Prepare only the data the native screens read. No website build or dist/ required.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { platformsBin } from '../../web/scripts/build.mts';
import { cached, fetchModels, models } from '../../web/scripts/models.mts';
import { hfFile } from '../../web/src/util.ts';
import { bundleCommunity } from './community.mjs';
import { bundleStations } from './stations.mjs';
import { bundleTranslationKeys } from './translation-keys.mjs';
import { webValue } from './web-source.mjs';

const android = fileURLToPath(new URL('../', import.meta.url));
const root = path.resolve(android, '../..');
const data = path.join(root, 'data');
const assets = path.join(android, 'app/build/santiagoAssets');
const output = path.join(assets, 'public');
fs.rmSync(assets, { recursive: true, force: true });
fs.mkdirSync(output, { recursive: true });

// Keep the prefixes used by Platforms, TranslationAssets and StationAssets. An APK ships one version of each.
fs.writeFileSync(path.join(output, 'platforms-native.bin'), platformsBin());
const dictionaries = path.join(output, 'i18n-native');
fs.mkdirSync(dictionaries);
for (const language of ['de', 'fr', 'it']) {
  const name = language + '.json';
  const words = JSON.parse(fs.readFileSync(path.join(root, 'shared/i18n', name), 'utf8'));
  fs.writeFileSync(path.join(dictionaries, name), JSON.stringify(words));
}

function copy(source, name) {
  const target = path.join(output, name);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.copyFileSync(source, target);
}

// StopReferences parses the JSON in the stop-image scripts. Explore reads only the bundled 480px JPEGs.
const patterns = [
  'ski/*.json',
  'mtb/*.json',
  'explore/*.json',
  'explore/photos/*-480.jpg',
  'stop-images/index.js',
  'stop-images/pca.js',
  'stop-images/p/*.js',
  'stop-images/thumbs/*.webp',
  'models/yolox/*.onnx',
  'models/yolox/LICENSE',
  'models/yolox/NOTICE.md',
  'models/hf/NOTICE.md',
];
for (const pattern of patterns) {
  const files = fs.globSync(pattern, { cwd: data });
  if (!files.length) throw new Error(`Missing Android assets: data/${pattern}`);
  for (const name of files) copy(path.join(data, name), name);
}

// What the map's engine asks for as `app:<path>` (docs/map-engine.md): the operators' own vehicles and which run where, and the
// iPhone's stations, stops, landmarks, bridges and tunnels. build.gradle leaves uncompressed what it reads in parts.
fs.cpSync(path.join(data, 'vehicles3d'), path.join(assets, 'vehicles3d'), {
  recursive: true,
  filter: (name) => path.basename(name) !== 'index.json',
});
fs.cpSync(path.join(root, 'apps/ios/Santiago/Resources/Stations'), path.join(assets, 'stations'), { recursive: true });
fs.cpSync(path.join(root, 'apps/ios/Santiago/Resources/Landmarks'), path.join(assets, 'landmarks'), {
  recursive: true,
});
const ways = path.join(assets, 'map');
fs.mkdirSync(ways);
for (const name of [
  'bridges.bin',
  'tunnels.bin',
  'shores.bin',
  'walls.bin',
  'cableways.bin',
  'cableway-feet.txt',
  'cableway-halls.txt',
]) {
  fs.copyFileSync(path.join(root, 'apps/ios/Santiago/Resources/Data/Map', name), path.join(ways, name));
}

// The survey of the railway tracks, how fast trains may go on them, and which each platform has (map/RailWays.kt): the iPhone's files.
const rails = path.join(assets, 'rails');
fs.mkdirSync(rails);
for (const name of ['rails.bin', 'rail-speeds.bin', 'platform-tracks.bin']) {
  fs.copyFileSync(path.join(root, 'apps/ios/Santiago/Resources/Data/Map', name), path.join(rails, name));
}

// OCR detector, recogniser and photo encoder. Verify the cached files even when building offline.
await fetchModels();
for (const model of models()) copy(cached(model), hfFile(model));

const languages = webValue(root, 'apps/web/src/translate.ts', 'LANGS');
fs.copyFileSync(path.join(root, 'shared/search-categories.json'), path.join(assets, 'categories.json'));
fs.writeFileSync(path.join(assets, 'languages.json'), JSON.stringify(languages));
const { missingImages } = bundleCommunity(root, assets);
if (missingImages.length) throw new Error(`Missing event pictures: ${missingImages.join(', ')}`);
bundleStations(root, assets);
bundleTranslationKeys(root, assets);
// The app reads these names instead of calling AssetManager.list("public") (PublicAssets.kt).
// Keep last: the steps above can still add to public/.
fs.writeFileSync(path.join(assets, 'public-files.json'), JSON.stringify(fs.readdirSync(output).sort()));
console.log('Prepared native Android assets');
