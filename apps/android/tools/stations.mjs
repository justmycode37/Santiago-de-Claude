// The parts of the train stations the tilted map draws as glass (map/StationAssets.kt), which the website no longer
// has (its stations are swisstopo's buildings): the surveyed roofs in apps/android/stations3d/exterior/ (its README says how
// they were made), and of each hand-made model (stations3d/<key>.js) its roofs and the rings of its floors at and above
// the street, as station-ghosts/<key>.json, so that a tilt need not read the whole model.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

/** @param {string} root the repository @param {string} output the APK's public/ */
export function bundleStations(root, output) {
  fs.cpSync(path.join(root, 'apps/android/stations3d/exterior'), path.join(output, 'stations3d/exterior'), {
    recursive: true,
    filter: (source) => !source.endsWith('.md'),
  });
  const models = path.join(root, 'data/stations3d'),
    ghosts = path.join(output, 'station-ghosts');
  fs.mkdirSync(ghosts, { recursive: true });
  const { STATION3D_INDEX: index } = run(path.join(models, 'index.js'));
  for (const key of new Set(Object.values(index))) {
    const file = path.join(models, `${key}.js`),
      model = run(file).STATION3D[key];
    // The website's build leaves the surveyed roofs out of its copy; the app's station view draws them.
    if (model.shellMesh) fs.copyFileSync(file, path.join(output, 'stations3d', `${key}.js`));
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

function run(file) {
  const window = {};
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), { window }, { filename: file, timeout: 10_000 });
  return window;
}
