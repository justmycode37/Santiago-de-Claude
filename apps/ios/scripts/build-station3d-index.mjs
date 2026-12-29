// Writes apps/ios/Santiago/Resources/Data/Station3D/station3d-index.json: which stations have a 3D model and which a layout,
// as data/stations3d/index.js and data/stations3d/layouts/index.js have it, with the models' names. The app reads newer lists from the
// deployed site; this one is for the first start and offline.
// Run from the repository root: node apps/ios/scripts/build-station3d-index.mjs
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import vm from 'node:vm';

const ctx = { window: {} };
vm.createContext(ctx);
const run = (file) => vm.runInContext(readFileSync(`data/stations3d/${file}`, 'utf8'), ctx);
run('index.js');
run('layouts/index.js');
const uics = ctx.window.STATION3D_INDEX,
  models = [];
for (const key of [...new Set(Object.values(uics))]) {
  run(`${key}.js`);
  const { name, uics: own } = ctx.window.STATION3D[key];
  models.push({ key, name, uic: own[0] });
  delete ctx.window.STATION3D[key];
}
const out = 'apps/ios/Santiago/Resources/Data/Station3D';
mkdirSync(out, { recursive: true });
writeFileSync(`${out}/station3d-index.json`, JSON.stringify({ models, uics, layouts: ctx.window.STATION_LAYOUT_IDS }));
console.log(models.length, 'models,', ctx.window.STATION_LAYOUT_IDS.length, 'layouts');
