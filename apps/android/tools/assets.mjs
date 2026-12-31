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
import { vehicleTops } from './vehicle-tops.mjs';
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
  'bridges/*.json',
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

// The operators' own vehicles on the map: which run where, and of the iPhone's models only what is seen from above.
const vehicles = path.join(assets, 'vehicles');
fs.mkdirSync(vehicles);
for (const name of ['vehicles.json', 'fleet.json']) {
  fs.copyFileSync(path.join(data, 'vehicles3d', name), path.join(vehicles, name));
}
const vehicleModels = path.join(root, 'apps/ios/Santiago/Resources/Vehicles');
for (const name of fs.globSync('*.svm', { cwd: vehicleModels })) {
  fs.writeFileSync(path.join(vehicles, name), vehicleTops(fs.readFileSync(path.join(vehicleModels, name))));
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
fs.copyFileSync(path.join(root, 'shared/map-overlays.json'), path.join(assets, 'map-overlays.json'));
fs.copyFileSync(path.join(root, 'shared/search-categories.json'), path.join(assets, 'categories.json'));
fs.writeFileSync(path.join(assets, 'languages.json'), JSON.stringify(languages));
const { missingImages } = bundleCommunity(root, assets);
if (missingImages.length) throw new Error(`Missing event pictures: ${missingImages.join(', ')}`);
bundleStations(root, output);
bundleTranslationKeys(root, assets);
// The app reads these names instead of calling AssetManager.list("public") (PublicAssets.kt).
// Keep last: the steps above can still add to public/.
fs.writeFileSync(path.join(assets, 'public-files.json'), JSON.stringify(fs.readdirSync(output).sort()));
console.log('Prepared native Android assets');
