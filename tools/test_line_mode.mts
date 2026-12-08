// Tests that a ride's category tells its mode (categoryMode in src/line-colors.ts, the page's modeOf): Railjet,
// Glacier Express, Bernina Express and Voralpen-Express are trains, not buses. Offline; exit code 1 on any failure.
//
//   node tools/test_line_mode.mts
import assert from 'node:assert/strict';
import { categoryMode } from '../src/line-colors.ts';

for (const c of ['IC', 'ic', 'RJ', 'RJX', 'GEX', 'BEX', 'VAE', 'S']) assert.equal(categoryMode(c), 'train', c);
assert.equal(categoryMode('T'), 'tram');
assert.equal(categoryMode('BAT'), 'boat');
assert.equal(categoryMode('FUN'), 'cable');
assert.equal(categoryMode('B'), 'bus');
assert.equal(categoryMode(null), 'bus');

console.log('Line modes passed.');
