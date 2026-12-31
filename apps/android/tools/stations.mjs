// Walking graphs and solids for StationCatalog.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { stationModelFile } from '../../web/scripts/build.mts';

/** @param {string} root the repository @param {string} output the APK's public/ */
export function bundleStations(root, output) {
  const stations = path.join(output, 'stations3d');
  const models = path.join(root, 'data/stations3d');
  fs.mkdirSync(stations, { recursive: true });
  for (const name of ['index.js', 'solid-index.js'])
    fs.copyFileSync(path.join(models, name), path.join(stations, name));
  const { STATION3D_INDEX: index } = run(path.join(models, 'index.js'));
  const { STATION3D_SOLID_INDEX: solid } = run(path.join(models, 'solid-index.js'));
  for (const key of new Set(Object.values(index))) {
    const file = path.join(models, `${key}.js`),
      text = fs.readFileSync(file, 'utf8'),
      model = run(file, text).STATION3D[key];
    // Keep the surveyed roof where the station viewer uses it. Elsewhere the solid already holds the shell.
    fs.writeFileSync(path.join(stations, `${key}.js`), model.shellMesh ? text : stationModelFile(text));
    if (solid[key]) fs.copyFileSync(path.join(models, `${key}.solid.js`), path.join(stations, `${key}.solid.js`));
  }
}

function run(file, text = fs.readFileSync(file, 'utf8')) {
  const window = {};
  vm.runInNewContext(text, { window }, { filename: file, timeout: 10_000 });
  return window;
}
