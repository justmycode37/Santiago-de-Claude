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
// Germany and Austria (docs/line-colours.md, "Germany and Austria")
for (const c of ['ICE', 'ECE', 'ECM', 'EN', 'NJ', 'FLX', 'WB', 'RE', 'RB', 'RS', 'IRE', 'MEX', 'CJX', 'REX', 'R', 'D', 'S']) assert.equal(categoryMode(c), 'train', c);
for (const c of ['U', 'STR', 'Tram', 'T']) assert.equal(categoryMode(c), 'tram', c);
for (const c of ['Fähre', 'FAEHRE', 'SCH']) assert.equal(categoryMode(c), 'boat', c);
for (const c of ['Bus', 'ALT', 'AST', 'RUF', 'SEV', 'N', 'X', 'EXB']) assert.equal(categoryMode(c), 'bus', c);

console.log('Line modes passed.');
