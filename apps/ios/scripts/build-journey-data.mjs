#!/usr/bin/env node
// Converts the web app's journey data to JSON for the iOS app (apps/ios/Santiago/Resources/Data/Journey/):
//   data/stations3d/index.js    → journey-station3d.json     (stop UIC number → 3D station model, for the 3D station button)
// Run from anywhere: node apps/ios/scripts/build-journey-data.mjs
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const out = join(root, 'apps/ios', 'Santiago', 'Resources', 'Data', 'Journey');
mkdirSync(out, { recursive: true });

const index = readFileSync(join(root, 'data/stations3d', 'index.js'), 'utf8');
const models = JSON.parse(
  index.slice(index.indexOf('{', index.indexOf('STATION3D_INDEX')), index.lastIndexOf('}') + 1),
);
writeFileSync(join(out, 'journey-station3d.json'), JSON.stringify(models));

console.log(`${Object.keys(models).length} stops with a 3D station`);
