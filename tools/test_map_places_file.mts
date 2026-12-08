// Tests for the tiles of map-places/ in columns (src/map-places-file.ts): rows come back as they went in, every tile
// of map-places/ reads and writes back to the same bytes, and a file of another format is not read. Offline; exit
// code 1 on any failure.
//
//   node tools/test_map_places_file.mts
import fs from 'node:fs';
import { isDeepStrictEqual } from 'node:util';
import { rowsOfTile, tileFile, tileFileName } from '../src/map-places-file.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

console.log('rows, in columns and back');
const rows: MapPlaceRow[] = [
  [7.439122, 46.948833, 3, 'Apotheke Bahnhof', { a: 'Bahnhofplatz 10, 3011 Bern', h: 'Mo-Fr 07:00-20:00', w: 'yes' }],
  [7.43, 46.95, 3, 0],
  [8.540212, 46.000001, 3, 'Löwen', { u: 'https://example.ch/', s: 2 }],
  [-0.000001, 47.5, 0, 0, { a: 'Weg 1', c: 1, e: 1 }],
  [7.1, 45.9, 7, 'Bank', { h: '24/7' }],
];
const file = tileFile('abc', rows);
// isDeepStrictEqual does not compare the order of an object's keys: a row's details may come back in another order
check(isDeepStrictEqual(rowsOfTile(JSON.parse(JSON.stringify(file))), rows), 'the same rows, in the same order, with the same details (keys in any order)');
check(file.c.join() === '3,3,0,1,7,1', 'categories as runs');
check(isDeepStrictEqual(file.d.a, [[0, 3], ['Bahnhofplatz 10, 3011 Bern', 'Weg 1']]), 'a detail field: its rows as steps, its values');
check(isDeepStrictEqual(rowsOfTile(tileFile('abc', [])), []), 'an empty tile');
let threw = false;
try { tileFile('abc', [[7.1234567, 46, 0, 0]]); } catch { threw = true; }
check(threw, 'a position with more than six decimals is refused, not rounded');
const refused = (row: unknown) => { try { tileFile('abc', [row as MapPlaceRow]); return false; } catch { return true; } };
check(refused([7.1, 46, 0, 0, {}]) && refused([7.1, 46, 0, 0, { a: undefined }]) && refused([7.1, 46, 0]) && refused([7.1, 46, 0, null]),
  'rows it could not give back as they are: empty details, a value undefined, no name');
check(rowsOfTile({ v: 'abc', rows } as unknown as MapPlaceTileFile) === null, 'a file of the builds before is not read');
const broken = (change: (f: MapPlaceTileFile) => void) => { const f = structuredClone(file); change(f); return rowsOfTile(f) === null; };
check(broken((f) => f.y.pop()) && broken((f) => f.n.pop()), 'columns of different lengths: not read');
check(broken((f) => { f.c[1]--; }) && broken((f) => { f.c[1]++; }) && broken((f) => f.c.pop()), 'category runs that do not cover the rows: not read');
check(broken((f) => { f.d.a![0][1] = 99; }) && broken((f) => { f.d.a![0][1] = 0; }) && broken((f) => { f.d.a![1].pop(); }),
  'details of a row outside the tile, of a row twice, or without their value: not read');

console.log('map-places/');
const dir = new URL('../map-places/', import.meta.url);
const index = JSON.parse(fs.readFileSync(new URL('index.json', dir), 'utf8')) as MapPlacesIndex;
let wrong = 0, total = 0;
for (const [key, , , , , count] of index.tiles) {
  const text = fs.readFileSync(new URL(tileFileName(key), dir), 'utf8');
  const tile = JSON.parse(text) as MapPlaceTileFile;
  const back = rowsOfTile(tile);
  total += back?.length ?? 0;
  if (!back || back.length !== count || tile.v !== index.version || JSON.stringify(tileFile(tile.v, back)) !== text) wrong++;
}
check(!wrong, `every tile reads, has the places the index says and writes back to the same file (${index.tiles.length} tiles, ${total} places; ${wrong} wrong)`);
check(fs.readdirSync(dir).length === index.tiles.length + 1, 'no other files');

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
