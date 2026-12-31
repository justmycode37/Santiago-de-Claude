// The three hosts of the map's engine name its functions by hand (docs/map-engine.md, "Hosts"), and no compiler of theirs reads the Rust.
// One that was taken out there would only be missed by the linker of a phone, and on the web not before the map is opened.
import fs from 'node:fs';
import path from 'node:path';
import { ROOT, deepEq, finish, group, ok, test } from './test-util.mts';

const read = (file: string) => fs.readFileSync(path.join(ROOT, file), 'utf8');
const all = (text: string, re: RegExp) => new Set([...text.matchAll(re)].map((m) => m[1]));
const missing = (wanted: Set<string>, there: Set<string>) => [...wanted].filter((name) => !there.has(name)).sort();
const sources = (dir: string, end: string): string =>
  fs
    .readdirSync(path.join(ROOT, dir), { recursive: true, encoding: 'utf8' })
    .filter((f) => f.endsWith(end))
    .map((f) => read(path.join(dir, f)))
    .join('\n');
const C_NAME = /\b(kante_(?:map|now)_\w+)\s*\(/g;
const RUST = 'engine/rust/crates/map/src',
  ANDROID = 'apps/android/app/src/main';

group('What the hosts call is in the engine');
const inC = all(read(`${RUST}/ffi.rs`), /extern "C" fn (kante_\w+)/g);
test('the header names what there is, and nothing else', () => {
  const header = all(read('apps/ios/KanteEngine/include/kante_map.h').replace(/\/\/.*/g, ''), C_NAME);
  ok(header.size > 20, 'functions are found');
  deepEq([missing(header, inC), missing(inC, header)], [[], []]);
});
test('iPhone', () => {
  const swift = all(sources('apps/ios/Santiago', '.swift'), C_NAME);
  ok(swift.has('kante_map_frame'), 'calls are found');
  deepEq(missing(swift, inC), []);
});
test('Android, through its own C++', () => {
  const cpp = read(`${ANDROID}/cpp/kante_map_jni.cpp`),
    kotlin = all(read(`${ANDROID}/kotlin/app/omniroute/santiago/map/MapEngineLibrary.kt`), /external fun (\w+)/g);
  ok(kotlin.has('frame'), 'calls are found');
  deepEq([missing(all(cpp, C_NAME), inC), missing(kotlin, all(cpp, /^MAP\(\w+, (\w+)\)/gm))], [[], []]);
});
test('the web', () => {
  const program = read('apps/web/src/map-engine/program.ts'),
    inWasm = all(read(`${RUST}/web.rs`), /pub (?:async )?fn (\w+)/g);
  // (free: of every class wasm-bindgen makes)
  inWasm.add('free');
  for (const name of ['WebMap', 'WebTiles']) {
    const body = new RegExp(`interface ${name} \\{([\\s\\S]*?)\\n\\}`).exec(program)?.[1] ?? '';
    const wanted = all(body, /^ {2}(\w+)\(/gm);
    ok(wanted.has('free'), `${name} is found`);
    deepEq(missing(wanted, inWasm), [], name);
  }
});
finish();
