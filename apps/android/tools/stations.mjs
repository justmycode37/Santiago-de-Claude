// Walking graphs and solids for StationCatalog. The tilted map also reads surveyed roofs, rail layouts and
// station-ghosts/<key>.json (the roof and floor rings, so that a tilt need not read the whole model).
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { stationLayoutFile, stationModelFile } from '../../web/scripts/build.mts';

/** @param {string} root the repository @param {string} output the APK's public/ */
export function bundleStations(root, output) {
  const stations = path.join(output, 'stations3d');
  const exterior = path.join(root, 'apps/android/stations3d/exterior');
  fs.mkdirSync(path.join(stations, 'exterior'), { recursive: true });
  for (const name of fs.readdirSync(exterior))
    if (name.endsWith('.json')) fs.copyFileSync(path.join(exterior, name), path.join(stations, 'exterior', name));
  const models = path.join(root, 'data/stations3d'),
    ghosts = path.join(output, 'station-ghosts');
  // StationAssets opens one rail station by UIC.
  const layouts = path.join(stations, 'layouts-native');
  fs.mkdirSync(layouts, { recursive: true });
  for (const name of fs.readdirSync(path.join(models, 'layouts'))) {
    if (!/^\d{5}\.json$/.test(name)) continue;
    const pack = JSON.parse(fs.readFileSync(path.join(models, 'layouts', name), 'utf8'));
    for (const uic of Object.keys(pack.stations))
      fs.writeFileSync(path.join(layouts, `${uic}.json`), stationLayoutFile(pack, uic));
  }

  for (const name of ['index.js', 'solid-index.js'])
    fs.copyFileSync(path.join(models, name), path.join(stations, name));
  fs.mkdirSync(ghosts, { recursive: true });
  const { STATION3D_INDEX: index } = run(path.join(models, 'index.js'));
  const { STATION3D_SOLID_INDEX: solid } = run(path.join(models, 'solid-index.js'));
  for (const key of new Set(Object.values(index))) {
    const file = path.join(models, `${key}.js`),
      text = fs.readFileSync(file, 'utf8'),
      model = run(file, text).STATION3D[key];
    // Keep the surveyed roof where the station viewer uses it. Elsewhere the solid already holds the shell.
    fs.writeFileSync(path.join(stations, `${key}.js`), model.shellMesh ? text : stationModelFile(text));
    if (solid[key]) fs.copyFileSync(path.join(models, `${key}.solid.js`), path.join(stations, `${key}.solid.js`));
    fs.writeFileSync(
      path.join(ghosts, `${key}.json`),
      JSON.stringify({
        shellMesh: model.shellMesh ?? [],
        floors: model.areas
          .filter((a) => a.level >= 0 && (a.kind === 'platform' || a.kind === 'floor'))
          .map((a) => a.ring),
      }),
    );
  }
}

function run(file, text = fs.readFileSync(file, 'utf8')) {
  const window = {};
  vm.runInNewContext(text, { window }, { filename: file, timeout: 10_000 });
  return window;
}
