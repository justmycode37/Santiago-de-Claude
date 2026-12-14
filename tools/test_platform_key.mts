// Tests for platformKey (src/util.ts): a platform's name as it compares, with the words of Switzerland, Germany and
// Austria. Offline.
//
//   node tools/test_platform_key.mts
import assert from 'node:assert/strict';
import { platformKey } from '../src/util.ts';

const want: [string, string][] = [
  ['7A-D', '7'], ['Kante H', 'H'], ['K1', 'K1'], ['–', ''], ['Gleis 12', '12'], ['Gl. 3', '3'], ['Perron 2', '2'],
  ['Voie 4', '4'], ['Binario 5', '5'], ['Steg 1', '1'],
  // Germany and Austria
  ['Bahnsteig 5', '5'], ['Bstg. 3', '3'], ['Bstg 3', '3'], ['Steig B', 'B'], ['Bussteig 4', '4'], ['Steig 12a', '12'],
  // a name that only begins like one of the words keeps itself
  ['Steigerweg', 'STEIGERWEG'],
];
for (const [ref, key] of want) assert.equal(platformKey(ref), key, ref);
console.log(`platformKey: ${want.length} passed`);
