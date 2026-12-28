// Run from the repository root. No browser server or modification of app sources.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { buildSync } from 'esbuild';

const here = import.meta.dirname;
const source = readFileSync('apps/web/src/station3d-solid.ts', 'utf8').replaceAll('\r\n', '\n');
// Execute the actual overview slice without invoking open() or loading route code.
// A moved boundary is a test failure. Both paths use the app's shader wrapper.
function part(from, to) {
  const start = source.indexOf(from),
    end = source.indexOf(to, start + 1);
  assert(start >= 0 && end > start, from + ' ... ' + to);
  return source.slice(start, end);
}
const bench = `
import * as THREE from 'three';
import { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';
import { STATION_COLOURS } from '../../src/station3d-colours.ts';
import { draw } from './adapter.mjs';
${part('const {\n  Box3,', '// Shared WebGL renderer pool')}
const window = {};
${readFileSync('data/stations3d/bern.js', 'utf8')}
${readFileSync('data/stations3d/bern.solid.js', 'utf8')}
const model=window.STATION3D.bern, solid=window.STATION3D_SOLID.bern;
const pov=false, focus=null, S=2.2, b=model.bbox, cx=(b[0]+b[2])/2, cy=(b[1]+b[3])/2;
const levels=solid.levels.slice().sort((a,b)=>a.id-b.id);
const shared={outline:null}, bern=solid;
${part('const CUT = {', 'const holed =')}
${part('const levelColour =', 'const flatShape =')}
${part('const inBox =', 'const segList =')}
${part('const addOutlined =', 'const addLines =')}
function current(P, _load, solid=bern){
  const world=new Group();
  ${part('shared.outline = lineMat', 'const wallLines =')}
  ${part('if (pov) shopFronts', 'if (pov) povTracks')}
  return world;
}
let wasm;
function rust(P,load,solid=bern){
  wasm ??= new WebAssembly.Instance(new WebAssembly.Module(load())).exports;
  return draw(wasm,model,solid,P,S,cutaway);
}
const palette=STATION_COLOURS.new.light;
`;
const tmp = mkdtempSync(join(tmpdir(), 'bern-'));
const binary = join(tmp, 'bern.wasm');
function bundle(tail, platform) {
  return buildSync({
    stdin: { contents: bench + tail, resolveDir: here, loader: 'ts' },
    write: false,
    bundle: true,
    platform,
    format: platform === 'node' ? 'cjs' : 'iife',
  }).outputFiles[0].text;
}

function check({ current, rust, solid, palette, STATION_COLOURS }) {
  assert.equal(solid.slabs.length, 62);
  assert.equal(
    solid.slabs.reduce((n, s) => n + s.rings.length - 1, 0),
    86,
  );
  assert.equal(solid.rooms.length, 60);
  // A second, non-neutral palette distinguishes the room categories.
  for (const P of [palette, STATION_COLOURS.old.dark]) {
    compare(solid, P, 'Bern');
  }
  // Compare individually as well, so a merged group cannot hide a missing feature.
  for (const [i, s] of solid.slabs.entries()) compare({ ...solid, slabs: [s], rooms: [] }, palette, 'slab ' + i);
  for (const [i, r] of solid.rooms.entries())
    compare({ ...solid, slabs: [], rooms: [r] }, STATION_COLOURS.old.dark, 'room ' + i);

  function compare(features, P, name) {
    const expected = current(P, undefined, features).children,
      actual = rust(P, () => readFileSync(binary), features).children;
    assert.equal(actual.length, expected.length);
    let triangles = 0,
      lines = 0,
      bytes = 0;
    const maximum = {};
    for (const [i, a] of actual.entries()) {
      const e = expected[i],
        where = name + ' batch ' + i + ' level ' + e.userData.level;
      assert.equal(a.type, e.type, where);
      assert.deepEqual(a.userData, e.userData, where);
      for (const key of ['type', 'vertexColors', 'opacity', 'transparent', 'side'])
        assert.equal(a.material[key], e.material[key], where + ' ' + key);
      assert(a.material.color.equals(e.material.color), where);
      const attrs = a.geometry.attributes;
      assert.deepEqual(Object.keys(attrs).sort(), Object.keys(e.geometry.attributes).sort(), where);
      assert.equal(a.geometry.index, null);
      assert.equal(e.geometry.index, null);
      if (a.isMesh) triangles += attrs.position.count / 3;
      else lines += attrs.position.count / 2;
      for (const [key, attr] of Object.entries(attrs)) {
        const other = e.geometry.attributes[key];
        assert.equal(attr.itemSize, other.itemSize, where);
        assert.equal(attr.count, other.count, where + ' ' + key);
        bytes += attr.array.byteLength;
        for (let j = 0; j < attr.array.length; j++) {
          const error = Math.abs(attr.array[j] - other.array[j]);
          if (!(error <= (key === 'position' ? 1e-5 : 1e-6)))
            assert.fail(where + ' ' + key + '[' + j + '] ' + attr.array[j] + ' expected ' + other.array[j]);
          maximum[key] = Math.max(maximum[key] ?? 0, error);
        }
      }
    }
    if (features === solid) console.log({ triangles, lines, bytes, maximum });
  }
}

function measure(model) {
  const run = (mode) =>
    JSON.parse(execFileSync(process.execPath, [join(here, 'timing.mjs'), model, binary, mode], { encoding: 'utf8' }));
  const cold = { current: [], rust: [] };
  for (let i = 0; i < 20; i++) {
    for (const name of i % 2 ? ['rust', 'current'] : ['current', 'rust']) cold[name].push(...run(name)[name]);
  }
  const warm = run('warm');
  function percentile(xs, p) {
    const sorted = xs.toSorted((a, b) => a - b);
    if (p === 0.5 && xs.length % 2 === 0) return (sorted[xs.length / 2] + sorted[xs.length / 2 - 1]) / 2;
    return sorted[Math.ceil(xs.length * p) - 1];
  }
  const summary = (samples) => {
    const times = samples.map((s) => s.ms);
    return { n: times.length, median: percentile(times, 0.5), p95: percentile(times, 0.95) };
  };
  console.log('Cold process memory, median peak and RSS change in KiB');
  for (const [name, samples] of Object.entries(cold)) {
    console.log(
      name,
      percentile(
        samples.map((s) => s.peakKiB),
        0.5,
      ),
      percentile(
        samples.map((s) => s.deltaKiB),
        0.5,
      ),
    );
  }
  console.log(
    'Wasm bytes, file / linear memory after first / last build',
    readFileSync(binary).length,
    cold.rust[0].wasmBytes,
    warm.rust.at(-1).wasmBytes,
  );
  const times = {
    coldCurrent: summary(cold.current),
    coldRust: summary(cold.rust),
    warmCurrent: summary(warm.current),
    warmRust: summary(warm.rust),
  };
  console.table(times);
  for (const mode of ['cold', 'warm']) {
    for (const key of ['median', 'p95']) {
      assert(times[mode + 'Rust'][key] <= times[mode + 'Current'][key], mode + ' ' + key + ' regression');
    }
  }
}
function render() {
  assert(process.env.CHROME, 'Set CHROME to a local Chromium executable');
  const script = bundle(
    `
    import {compareViews} from './render.mjs';
    try {
      const bytes=Uint8Array.from(atob('${readFileSync(binary, 'base64')}'),c=>c.charCodeAt(0));
      document.body.textContent=JSON.stringify(compareViews(current(palette),rust(palette,()=>bytes),palette));
    }catch(error){document.body.textContent=String(error)}
  `,
    'browser',
  );
  const html = join(tmp, 'bern.html');
  writeFileSync(join(tmp, 'render.js'), script);
  writeFileSync(html, '<!doctype html><body><script src="render.js"></script>');
  const page = execFileSync(
    process.env.CHROME,
    [
      '--headless',
      '--disable-background-networking',
      '--disable-extensions',
      '--no-first-run',
      '--use-angle=swiftshader',
      '--enable-unsafe-swiftshader',
      '--user-data-dir=' + join(tmp, 'profile'),
      '--dump-dom',
      pathToFileURL(html).href,
    ],
    { encoding: 'utf8', timeout: 30000, windowsHide: true },
  );
  const views = JSON.parse(page.match(/<body>(.+)<\/body>/)?.[1] ?? page);
  console.log(views);
  assert.equal(views.length, 2);
  for (const v of views) {
    assert(v.foreground > 10000);
    assert.equal(v.different, 0);
  }
}
try {
  execFileSync(
    'rustc',
    [
      '--edition',
      '2021',
      '--target',
      'wasm32-unknown-unknown',
      '--crate-type',
      'cdylib',
      '-O',
      '-C',
      'strip=symbols',
      '-o',
      binary,
      'engine/rust/station3d/lib.rs',
    ],
    { stdio: 'inherit' },
  );
  const model = join(tmp, 'model.cjs');
  writeFileSync(
    model,
    bundle(
      'export {current,rust,solid,palette,STATION_COLOURS}; export const memory=()=>wasm?.memory.buffer.byteLength;',
      'node',
    ),
  );
  check((await import(pathToFileURL(model))).default);
  render();
  measure(model);
} finally {
  rmSync(tmp, { recursive: true, force: true, maxRetries: 5 });
}
