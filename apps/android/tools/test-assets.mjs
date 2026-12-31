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
  'bridges/index.json',
  'bridges/12-*.json',
  'map-places/index.json',
  'map-places/*.c.json',
  'ski/areas.json',
  'ski/maps.json',
  'mtb/areas.json',
  'explore/photos.json',
  'explore/photos/*-480.jpg',
  'stations3d/index.js',
  'stations3d/solid-index.js',
  'stations3d/bern.js',
  'stations3d/bern.solid.js',
  'stations3d/layouts-*/*.json',
  'stations3d/exterior/index.json',
  'station-ghosts/bern.json',
  'stop-images/index.js',
  'stop-images/pca.js',
  'stop-images/p/*.js',
  'stop-images/thumbs/*.webp',
  'i18n-*/de.json',
  'i18n-*/fr.json',
  'i18n-*/it.json',
])
  assert.ok(fs.globSync(pattern, { cwd: pub }).length, pattern);

const vehicles = path.join(assets, 'vehicles');
const cars = JSON.parse(fs.readFileSync(path.join(vehicles, 'vehicles.json'), 'utf8')).cars;
for (const file of new Set(cars.map((car) => car.id.split('/')[0]))) {
  const model = fs.readFileSync(path.join(vehicles, file + '.svm'));
  const start = 8 + model.readUInt32LE(4);
  const tops = new Map(JSON.parse(model.toString('utf8', 8, start)).cars.map((car) => [car.name, car.top]));
  for (const car of cars.filter((car) => car.id.startsWith(file + '/'))) {
    const [from, size] = tops.get(car.id.slice(file.length + 1));
    assert.equal(model.toString('latin1', start + from + 1, start + from + 4), 'PNG', car.id);
    assert.ok(size > 0 && start + from + size <= model.length, car.id);
  }
}

for (const name of ['rails.bin', 'rail-speeds.bin', 'platform-tracks.bin'])
  assert.ok(fs.statSync(path.join(assets, 'rails', name)).size > 0);

const camera = new URL('../app/src/main/kotlin/app/omniroute/santiago/camera/VisionModels.kt', import.meta.url);
const models = [...fs.readFileSync(camera, 'utf8').matchAll(/"([^"]+\.onnx)"/g)];
assert.equal(models.length, 5);
for (const [, model] of models) assert.ok(fs.statSync(path.join(pub, 'models', model)).size > 0);

for (const file of fs.readdirSync(pub, { recursive: true })) {
  const name = file.replaceAll('\\', '/');
  if (/^(stations3d\/[\w-]+(?:\.solid)?|stop-images\/(index|pca|p\/[0-9_]+))\.js$/.test(name)) continue;
  assert.doesNotMatch(name, /\.(html|js|css|wasm|webmanifest|avif)$/);
}
