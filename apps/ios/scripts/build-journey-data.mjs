#!/usr/bin/env node
// Converts the web app's journey data to JSON for the iOS app (apps/ios/Santiago/Resources/Data/Journey/):
//   apps/web/src/line-color-data.ts → journey-line-colors.json   (operator → line → "RRGGBB [TTTTTT]", docs/line-colours.md)
//   data/stops/shelter.js             → journey-shelter.json       (what is over each boarding point, docs/less-outside.md)
//   data/stations3d/index.js    → journey-station3d.json     (stop UIC number → 3D station model, for the 3D station button)
// Run from anywhere: node apps/ios/scripts/build-journey-data.mjs
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const out = join(root, 'apps/ios', 'Santiago', 'Resources', 'Data', 'Journey');
mkdirSync(out, { recursive: true });

const colors = readFileSync(join(root, 'apps/web/src', 'line-color-data.ts'), 'utf8');
const start = colors.indexOf('= {', colors.indexOf('export const LINE_COLOR_DATA')) + 2;
const end = colors.lastIndexOf('};') + 1;
const table = JSON.parse(colors.slice(start, end).replace(/,(\s*})/g, '$1'));
writeFileSync(join(out, 'journey-line-colors.json'), JSON.stringify(table));

const shelter = readFileSync(join(root, 'data/stops/shelter.js'), 'utf8');
const data = JSON.parse(
  shelter.slice(shelter.indexOf('{', shelter.indexOf('SHELTER_DATA')), shelter.lastIndexOf('}') + 1),
);
writeFileSync(join(out, 'journey-shelter.json'), JSON.stringify(data));

const index = readFileSync(join(root, 'data/stations3d', 'index.js'), 'utf8');
const models = JSON.parse(
  index.slice(index.indexOf('{', index.indexOf('STATION3D_INDEX')), index.lastIndexOf('}') + 1),
);
writeFileSync(join(out, 'journey-station3d.json'), JSON.stringify(models));

console.log(
  `${Object.keys(models).length} stops with a 3D station, ${Object.keys(table).length} operators, ${data.s.split(',').length + data.s.split(';').length - 1} boarding points (${data.date})`,
);
