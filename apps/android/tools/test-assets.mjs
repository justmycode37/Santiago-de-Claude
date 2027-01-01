// After npm run assets. The remaining .js files are data read by StationScript and StopReferences.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { gunzipSync } from 'node:zlib';

const assets = fileURLToPath(new URL('../app/build/santiagoAssets/', import.meta.url));
const pub = path.join(assets, 'public');
const names = JSON.parse(fs.readFileSync(path.join(assets, 'public-files.json'), 'utf8'));
assert.deepEqual(names, fs.readdirSync(pub).sort());
const pack = names.filter((name) => /^platforms-.*\.bin$/.test(name));
assert.equal(pack.length, 1);
assert.equal(gunzipSync(fs.readFileSync(path.join(pub, pack[0]))).toString('ascii', 0, 4), 'PLF2');

for (const pattern of [
  'map-places/index.json',
  'map-places/*.c.json',
  'ski/areas.json',
  'ski/maps.json',
  'mtb/areas.json',
  'explore/photos.json',
  'explore/photos/*-480.jpg',
  'stop-images/index.js',
  'stop-images/pca.js',
  'stop-images/p/*.js',
  'stop-images/thumbs/*.webp',
  'i18n-*/de.json',
  'i18n-*/fr.json',
  'i18n-*/it.json',
])
  assert.ok(fs.globSync(pattern, { cwd: pub }).length, pattern);

const vehicles = path.join(assets, 'vehicles3d');
const cars = JSON.parse(fs.readFileSync(path.join(vehicles, 'vehicles.json'), 'utf8')).cars;
for (const file of new Set(cars.map((car) => car.id.split('/')[0]))) {
  assert.ok(fs.statSync(path.join(vehicles, file + '.bin')).size > 0, file);
}

for (const pattern of [
  'stations3d/places.json',
  'stations3d/index.js',
  'stations3d/solid-index.js',
  'stations3d/bern.js',
  'stations3d/bern.solid.js',
  'stations3d/layouts/*.json',
  'stations3d/layouts/index.js',
  'landmarks/landmarks.json',
  'landmarks/*.slm',
])
  assert.ok(fs.globSync(pattern, { cwd: assets }).length, pattern);
// Every file of the app that the engine names.
const engine = path.join(import.meta.dirname, '../../../engine/rust/crates/map/src');
const asked = fs
  .globSync('**/*.rs', { cwd: engine })
  .flatMap((f) => [...fs.readFileSync(path.join(engine, f), 'utf8').matchAll(/"app:([\w-]+\/[\w-]+\.\w+)["#]/g)]);
assert.ok(asked.length > 6);
for (const [, name] of asked) assert.ok(fs.statSync(path.join(assets, name)).size > 0, name);
for (const name of ['rails.bin', 'rail-speeds.bin', 'platform-tracks.bin'])
  assert.ok(fs.statSync(path.join(assets, 'rails', name)).size > 0);

const camera = new URL('../app/src/main/kotlin/app/omniroute/santiago/camera/VisionModels.kt', import.meta.url);
const models = [...fs.readFileSync(camera, 'utf8').matchAll(/"([^"]+\.onnx)"/g)];
assert.equal(models.length, 5);
for (const [, model] of models) assert.ok(fs.statSync(path.join(pub, 'models', model)).size > 0);

for (const file of fs.readdirSync(pub, { recursive: true })) {
  const name = file.replaceAll('\\', '/');
  if (/^stop-images\/(index|pca|p\/[0-9_]+)\.js$/.test(name)) continue;
  assert.doesNotMatch(name, /\.(html|js|css|wasm|webmanifest|avif)$/);
}
