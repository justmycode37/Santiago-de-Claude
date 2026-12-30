// Where the stations are whose levels the map can show: data/stations3d/places.json, [key, name, lng, lat, metres they reach], sorted by name.
//   node tools/stations3d-places.mts          writes it
//   node tools/stations3d-places.mts --check  says whether it is up to date
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { rulesWasm } from '../apps/web/scripts/rules.mts';
import { loadRulesFrom, rulesNow } from '../apps/web/src/rules.ts';
import { decodeLayout, stationFile } from '../apps/web/src/station-layout-decode.ts';
import { MEASURED, offered, placed } from '../apps/web/src/app/levels/plan.ts';

const DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), '../data/stations3d'),
  FILE = path.join(DIR, 'places.json');
type Place = [key: string, name: string, lng: number, lat: number, reach: number];

const text = (file: string) => fs.readFileSync(path.join(DIR, file), 'utf8');
function placeOf(model: StationModel, solid: StationSolid): Place[] {
  const s = placed(model, solid).solid;
  if (offered(s).length < 2) return [];
  const all = s.slabs.flatMap((b) => b.rings[0] ?? []),
    range = (n: 0 | 1) => {
      const v = all.map((p) => p[n]);
      return [v.reduce((a, b) => Math.min(a, b)), v.reduce((a, b) => Math.max(a, b))];
    };
  const [x0, x1] = range(0),
    [y0, y1] = range(1),
    [lng, lat] = s.origin;
  return [
    [
      s.key,
      s.name,
      +(lng + (x0 + x1) / 2 / (111320 * Math.cos((lat * Math.PI) / 180))).toFixed(6),
      +(lat + (y0 + y1) / 2 / 110540).toFixed(6),
      Math.ceil(Math.hypot(x1 - x0, y1 - y0) / 2),
    ],
  ];
}
/** The rules have to be loaded: they read the stations' files. */
export function places(): Place[] {
  const rules = rulesNow()!,
    keys = fs.readdirSync(DIR).flatMap((f) => /^(.+)\.solid\.js$/.exec(f)?.[1] ?? []),
    out = keys.flatMap((k) =>
      placeOf(stationFile(rules, text(`${k}.js`), k, 'model'), stationFile(rules, text(`${k}.solid.js`), k, 'solid')),
    );
  for (const key of Object.keys(MEASURED)) {
    const uic = key.slice(5),
      { model, solid } = decodeLayout(rules, text(`layouts/${uic.slice(0, 5)}.json`), uic);
    out.push(...placeOf(model, solid));
  }
  return out.sort((a, b) => a[1].localeCompare(b[1], 'de') || (a[0] < b[0] ? -1 : 1));
}
export const placesText = (all = places()) => `[\n${all.map((p) => JSON.stringify(p)).join(',\n')}\n]\n`;
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  await loadRulesFrom(`data:application/wasm;base64,${fs.readFileSync(rulesWasm()).toString('base64')}`);
  const made = placesText();
  if (!process.argv.includes('--check')) fs.writeFileSync(FILE, made);
  else if (made !== fs.readFileSync(FILE, 'utf8')) {
    console.error('data/stations3d/places.json is old: node tools/stations3d-places.mts');
    process.exitCode = 1;
  }
}
