// The stations with their levels, for the map's engine (docs/map-engine.md, "Levels of a station") and StationCatalog.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { stationLayoutFile, stationModelFile } from '../../web/scripts/build.mts';

/** @param {string} root the repository @param {string} assets the APK's */
export function bundleStations(root, assets) {
  const stations = path.join(assets, 'stations3d');
  const models = path.join(root, 'data/stations3d');
  // StationCatalog opens one rail station by UIC, the engine a pack of them.
  const layouts = path.join(stations, 'layouts-native');
  fs.mkdirSync(layouts, { recursive: true });
  for (const name of fs.readdirSync(path.join(models, 'layouts'))) {
    if (!/^\d{5}\.json$/.test(name)) continue;
    const pack = JSON.parse(fs.readFileSync(path.join(models, 'layouts', name), 'utf8'));
    fs.mkdirSync(path.join(stations, 'layouts'), { recursive: true });
    fs.writeFileSync(path.join(stations, 'layouts', name), JSON.stringify(pack));
    for (const uic of Object.keys(pack.stations))
      fs.writeFileSync(path.join(layouts, `${uic}.json`), stationLayoutFile(pack, uic));
  }

  for (const name of ['places.json', 'index.js', 'solid-index.js'])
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
