// The stations' buildings for the app's 3D map: the first 48 bits of each building's id from data/map/station-buildings.json, sorted,
// six bytes each (big-endian). Run after that file changes: node apps/ios/scripts/build-station-buildings.mjs
import { readFileSync, writeFileSync } from 'node:fs';
const root = new URL('../../../', import.meta.url);
const { stations } = JSON.parse(readFileSync(new URL('data/map/station-buildings.json', root), 'utf8'));
const keys = [
  ...new Set(
    Object.values(stations)
      .flat()
      .map((id) => /^ID_([0-9A-F]{8})-([0-9A-F]{4})/i.exec(id))
      .filter(Boolean)
      .map((m) => (m[1] + m[2]).toLowerCase()),
  ),
].sort();
writeFileSync(
  new URL('apps/ios/Santiago/Resources/Data/Map/station-buildings.bin', root),
  Buffer.from(keys.join(''), 'hex'),
);
console.log(keys.length, 'buildings');
