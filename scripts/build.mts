// Builds the site into dist/: the folder GitHub Pages publishes and `npm run dev` serves.
//
//   node scripts/build.mts             everything, for local use
//   node scripts/build.mts --release   only what is published (no *-dev.html pages, no local config.js), minified
//   node scripts/build.mts --release --no-config   the same, and the pages name no config.js (GitHub Pages: none is
//                                      published there); without it they still do, for one put into dist/ after
//                                      the build (an app package's, with appUrl: config.example.js)
//
// A release is minified: the scripts (their source maps still show the browser's tools the sources), the styles in
// the pages and the stylesheets in the repository root; the lines of the pages that are only a comment are left
// out. A local build is not, so what runs reads like the sources.
//
// What goes into dist/ (esbuild does the TypeScript and the bundling):
//   ENTRIES            → the pages' modules: each bundled with what it imports into dist/<its path under src/>-<hash>.js
//                        (src/main.ts → main-<hash>.js). What they load with import() is a file of its own in
//                        dist/chunks/, fetched only when it is first needed, as is code they share. Source maps.
//                        Every file is named by its content: see "Files and deploys" in docs/development.md.
//   SCRIPTS, workers   → plain scripts outside the bundle, each its own file with its source map (src/translate.ts →
//                        translate-<hash>.js; the service worker as sw.js)
//   *.html             → copied, with every line "<!-- build: src/… -->" replaced by that script: a module of
//                        ENTRIES as <script type="module" src="…"> (with <link rel="modulepreload"> for the files it
//                        imports, so they download alongside it), anything else written into the page as a plain
//                        <script> (src/inline: theme, first visit, early location and map style; src/pages)
//   *.css *.js         → copied (the .js files in the repository root are generated data and config.js; a release
//   manifest.webmanifest   minifies the stylesheets), and the app's manifest (icons/ holds its icons)
//   NAMED_DATA         → data made from files of the repository, named by its content (platforms.js →
//                        platforms-<hash>.bin, the same data packed and zipped: src/platform-pack.ts; shelter.js →
//                        shelter-<hash>.js; the stations' two index scripts → station-index-<hash>.js and
//                        station-layout-index-<hash>.js, which index.html names so; Draco's decoder → draco-decoder-<hash>.js and .wasm; the stations'
//                        buildings → station-buildings-<hash>.bin)
//   NAMED_DIRS         → the same, a file each in a folder named by the content of all: the station layouts
//                        (stations3d/layouts/<5 digits>.json → stations3d/layouts-<hash>/<uic>.json), the app's own
//                        languages (i18n-<hash>/)
//   STATIC_DIRS, DEMO  → copied
//   libraries          → MapLibre, three.js and onnxruntime-web from node_modules (the versions in
//                        package.json), each in a folder named by its content (maplibre-<hash>/, …: LIBRARIES)
//   models/hf/         → the image models of Hugging Face the pages use, downloaded when the site is built
//                        (scripts/models.mts) and checked against their SHA-256
//
// Types are not checked here (`npm run check` does that), so a type error never blocks a build.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import * as esbuild from 'esbuild';
import { cached as cachedModel, models } from './models.mts';
import { hfFile } from '../src/util.ts';
import { buildingKey } from '../src/building-tiles.ts';
import { STATION_INDEX } from '../src/sw/names.ts';

export const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
export const DIST = path.join(ROOT, 'dist');
export const SRC = path.join(ROOT, 'src');

/** The pages' modules. A page loads one with the marker "<!-- build: src/main.ts type="module" -->". */
const ENTRIES = ['src/main.ts', 'src/pages/scan-bench.ts', 'src/pages/station3d-solid.page.ts'];
/** Plain scripts beside the bundle, loaded with their own <script src>: translate.js runs before maplibre has downloaded. */
const SCRIPTS = ['src/translate.ts'];
/**
 * The live vehicles' worker (src/app/live-vehicles.ts starts it): dist/lines-worker-<hash>.js, a plain script with what
 * it imports written into it; the modules know its name (__LINES_WORKER__).
 */
const LINES_WORKER = 'src/app/lines-worker.ts';
/** The buildings in 3D's worker (src/app/buildings.ts starts it): dist/buildings-worker-<hash>.js, made the same way;
 *  the modules know its name (__BUILDINGS_WORKER__). It fetches and decodes their cells off the page's thread. */
const BUILDINGS_WORKER = 'src/app/buildings-worker.ts';
/** The platform data's worker (src/app/platforms.ts starts it): dist/platforms-worker-<hash>.js, made the same way;
 *  the modules know its name (__PLATFORMS_WORKER__). It unzips and reads platforms.bin off the page's thread. */
const PLATFORMS_WORKER = 'src/app/platforms-worker.ts';
/** The PP-OCR reader's worker (src/ppocr-reader.ts starts it): dist/ppocr-worker-<hash>.js, made the same way, with
 *  ppocr.ts written into it; the modules know its name (__PPOCR_WORKER__). Scan and the AR camera read text there. */
const PPOCR_WORKER = 'src/ppocr-worker.ts';
/** The service worker (src/main.ts registers it): dist/sw.js, under a name that stays the same. */
const SERVICE_WORKER = 'src/sw/sw.ts';
/**
 * MapLibre, the version installed (package.json), published with the site: its files as they are in a folder named by
 * their content (maplibre-<hash>/, LIBRARIES), fetched on the site's own connection instead of a second one to
 * a CDN. The modules import 'maplibre-gl'; esbuild leaves that as an import of MAPLIBRE_URL#<the folder> (a stand-in:
 * unpkg's address of the same file; the folder in it, so a file's hash changes with it), which each file of the bundle
 * then names by its own way to the folder (localMapLibre()),
 * so the page needs no import map for it (Safari has import maps only from 16.4). The pages name unpkg's addresses
 * too (index.html: the preloads and the stylesheet), checked against the installed version and written as the folder.
 */
const MAPLIBRE_VERSION = (JSON.parse(fs.readFileSync(path.join(ROOT, 'node_modules/maplibre-gl/package.json'), 'utf8')) as { version: string }).version;
const MAPLIBRE_CDN = `https://unpkg.com/maplibre-gl@${MAPLIBRE_VERSION}/dist/`;
const MAPLIBRE_URL = `${MAPLIBRE_CDN}maplibre-gl.mjs`;
/**
 * three.js, the same way (three-<hash>/): the pages' import maps name unpkg's addresses of the version installed
 * (three.module.min.js and the addons' folder), checked and written as the folder (buildPage()). Of the addons only
 * those a module imports (and the files they import) are published.
 */
const THREE_VERSION = (JSON.parse(fs.readFileSync(path.join(ROOT, 'node_modules/three/package.json'), 'utf8')) as { version: string }).version;
/** Loaded by the pages from their import map (three.js) or by their address (maplibre): left as imports. */
const EXTERNAL = ['three', 'three/addons/*', MAPLIBRE_URL];
const ALIAS = { 'maplibre-gl': MAPLIBRE_URL };
/** A file published from node_modules: [its path in the library's folder, its path under node_modules/]. */
type LibraryFile = [published: string, source: string];
/**
 * The libraries the pages load, published with the site from node_modules, each in a folder named by the content of its
 * files (<name>-<hash>/: 10 hex digits, by which src/sw/sw.ts knows them): no page asks a CDN for them. The modules
 * know the folders of those they load themselves through esbuild's define (`define`), relative to the site.
 * `addons`: three.js's addons the modules import.
 */
const LIBRARIES: { name: string; define?: string; files: (addons: Set<string>) => LibraryFile[] }[] = [
  // (with their source maps; the worker is found next to maplibre-gl.mjs, by its name)
  { name: 'maplibre', files: () => ['maplibre-gl.mjs', 'maplibre-gl.mjs.map', 'maplibre-gl-worker.mjs', 'maplibre-gl-worker.mjs.map', 'maplibre-gl.css']
    .map((f) => [f, `maplibre-gl/dist/${f}`]) },
  { name: 'three', files: (addons) => [['three.module.min.js', 'three/build/three.module.min.js'],
    ...threeAddons(addons).map((f): LibraryFile => [`addons/${f}`, `three/examples/jsm/${f}`])] },
  // the WebAssembly runtime only (ort.wasm.min.js), as a plain script, and what it loads beside it: Scan's photo model
  // and sign reader (src/stopvision.ts, src/ppocr.ts) and the AR camera's display reader (src/extensions/ar/index.ts)
  { name: 'ort', define: '__ORT_DIST__', files: () => ['ort.wasm.min.js', 'ort.wasm.min.js.map', 'ort-wasm-simd-threaded.mjs', 'ort-wasm-simd-threaded.wasm']
    .map((f) => [f, `onnxruntime-web/dist/${f}`]) },
];
/** A folder named by a library's files (LIBRARIES), as the build checks for it. */
const LIBRARY_DIR = new RegExp(`(^|/)(?:${LIBRARIES.map((l) => l.name).join('|')})-[0-9a-f]{10}/`);
/**
 * A line in a page that a script from src/ replaces: "<!-- build: src/inline/early.ts -->". Attributes after the
 * path go onto the <script> tag: "<!-- build: src/main.ts type="module" -->".
 */
const MARKER = /^([ \t]*)<!-- build: (src\/[\w./-]+)((?: [a-z]+="[^"]*")*) -->[ \t]*$/gm;
/** Folders the page loads files from. */
export const STATIC_DIRS = ['icons', 'event-images', 'stop-images', 'stations3d', 'models', 'map-places', 'bridges', 'ski', 'mtb', 'profile-website'];
/** The demo page and what the two demo pages (demo.html, demo/index.html) show. */
const DEMO_PAGE = 'demo/index.html';
const DEMO = ['demo/opening.jpg', 'demo/santiago.mp4', 'demo/play-1e5ef0e1b62a.mp4'];
/** In the repository root, but not published: the development pages, the config template and a local config. */
const notReleased = (file: string) => /-dev\.html$/.test(file) || file === 'config.example.js' || file === 'config.js';
/** Draco's decoder for the browser and its WebAssembly, as the draco3d package has them. */
const DRACO_JS = 'node_modules/draco3d/draco_decoder_nodejs.js', DRACO_WASM = 'node_modules/draco3d/draco_decoder.wasm';
/**
 * Data the page loads under a name by its content, like the scripts (<name>-<hash>.<ext>), made from files in the
 * repository root (`from`, which are not published themselves): the modules know the name through esbuild's define
 * (`define`), so a page never reads the data of another build. See "Files and deploys" in docs/development.md.
 */
const NAMED_DATA: { file: string; define: string; from: string[]; make: () => Buffer; page?: string }[] = [
  { file: 'platforms.bin', define: '__PLATFORMS__', from: ['platforms.js', 'src/platform-pack.ts'], make: platformsBin },
  { file: 'shelter.js', define: '__SHELTER__', from: ['shelter.js'], make: () => fs.readFileSync(path.join(ROOT, 'shelter.js')) },
  // Google's Draco decoder (the draco3d package, package.json): the worker that decodes the buildings in 3D loads its
  // script and its WebAssembly when the first cell comes (src/app/buildings-worker.ts)
  { file: 'draco-decoder.js', define: '__DRACO_JS__', from: [DRACO_JS], make: () => fs.readFileSync(path.join(ROOT, DRACO_JS)) },
  { file: 'draco-decoder.wasm', define: '__DRACO_WASM__', from: [DRACO_WASM], make: () => fs.readFileSync(path.join(ROOT, DRACO_WASM)) },
  // the stations' buildings among the buildings in 3D, which the map tints (src/app/buildings.ts)
  { file: 'station-buildings.bin', define: '__STATION_BUILDINGS__', from: ['data/station-buildings.json'], make: stationBuildingsBin },
  // the two index scripts of the stations that index.html loads before main runs (`page`: the address the page writes,
  // which the build replaces by the name by content, so the worker answers them from its cache: STATION_INDEX in
  // src/sw/sw.ts). The files under their own names stay published for a page of a deploy before.
  { file: 'station-index.js', define: '__STATION_INDEX__', from: ['stations3d/index.js'], page: 'stations3d/index.js',
    make: () => fs.readFileSync(path.join(ROOT, 'stations3d/index.js')) },
  { file: 'station-layout-index.js', define: '__STATION_LAYOUT_INDEX__', from: ['stations3d/layouts/index.js'], page: 'stations3d/layouts/index.js',
    make: () => fs.readFileSync(path.join(ROOT, 'stations3d/layouts/index.js')) },
];
const fromNamedData = (file: string) => NAMED_DATA.some((d) => d.from.includes(file));
/**
 * Data the page loads a file at a time from a folder named by the content of all of them (<dir>-<hash>/<name>), made
 * from files of the repository (`from`): the modules know the folder through esbuild's define, as for NAMED_DATA.
 */
const NAMED_DIRS: { dir: string; define: string; from: () => string[]; make: () => Map<string, string> }[] = [
  // the station layouts, a file a station (src/station-layout.ts); the packs they come from are also published as
  // they are (stations3d/layouts/), for a page of a deploy before
  { dir: 'stations3d/layouts', define: '__STATION_LAYOUTS__', from: layoutPackFiles, make: stationLayoutFiles },
  // the app's own German, French and Italian (src/translate.ts), a file a language
  { dir: 'i18n', define: '__I18N__', from: i18nFiles,
    make: () => new Map(i18nFiles().map((f) => [path.basename(f), JSON.stringify(JSON.parse(fs.readFileSync(path.join(ROOT, f), 'utf8')))])) },
];
/** src/i18n/<lang>.json, the app's own translations (src/translate.ts). */
function i18nFiles(): string[] {
  const dir = path.join(ROOT, 'src/i18n');
  return fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => /^[a-z]{2}\.json$/.test(f)).sort().map((f) => `src/i18n/${f}`) : [];
}

const web = (file: string) => file.split(path.sep).join('/');

/** What esbuild writes: today's syntax as it is (nothing lowered), and the text as written (no \u escapes). */
const OUTPUT = { target: 'esnext', charset: 'utf8', logLevel: 'silent' } as const;
/** esbuild's options for a build: OUTPUT, minified for a release. */
const output = (release: boolean) => ({ ...OUTPUT, minify: release });

/** esbuild's errors as one message: "src/x.ts:12:3: Expected ";" but found "}"". */
function failed(e: unknown): Error {
  const errors = (e as esbuild.BuildFailure).errors;
  if (!errors) return e instanceof Error ? e : new Error(String(e));
  return new Error(errors.map((m) => (m.location ? `${m.location.file}:${m.location.line}:${m.location.column}: ` : '') + m.text).join('\n'), { cause: e });
}
function buildSync<T extends esbuild.BuildOptions>(options: esbuild.SameShape<esbuild.BuildOptions, T>): esbuild.BuildResult<T> {
  try { return esbuild.buildSync(options); } catch (e) { throw failed(e); }
}

/** A file of dist/ the build makes: its path under dist/ and its content. */
interface Made { file: string; content: string | Uint8Array }
/**
 * Each entry of ENTRIES and each script of SCRIPTS: the file it became, the files it imports (modulepreload), and
 * for an entry every file it can load, each with the files it imports (what src/lazy.ts reads, `bundle-files`).
 */
type Built = Map<string, { file: string; imports: string[]; graph?: Record<string, string[]> }>;
/** What the last build of the scripts wrote: removed when the next one has written its own (npm run dev). */
let written = new Set<string>();

const served = (file: string) => web(path.relative(DIST, file));
const outputs = (files: esbuild.OutputFile[]): Made[] => files.map((f) => ({ file: served(f.path), content: f.contents }));

/**
 * The modules of ENTRIES, bundled: every file is named by its content (main-<hash>.js, chunks/<name>-<hash>.js),
 * so a page and the files it loads are always of one build. See "Files and deploys" in docs/development.md.
 */
export function bundle(release: boolean, built: Built, workers: { lines: string; buildings: string; platforms: string; ppocr: string }, data: Record<string, string>, maplibreDir: string, addons: Set<string>): Made[] {
  const result = buildSync({
    ...output(release), absWorkingDir: ROOT, entryPoints: ENTRIES, bundle: true, splitting: true, format: 'esm',
    outdir: DIST, outbase: SRC, entryNames: '[dir]/[name]-[hash]', chunkNames: 'chunks/[name]-[hash]', sourcemap: true,
    // MapLibre's stand-in names its folder too, so that is in the content esbuild names the files by
    external: [...EXTERNAL, maplibreStandIn(maplibreDir)], alias: { ...ALIAS, 'maplibre-gl': maplibreStandIn(maplibreDir) }, metafile: true, write: false, define: { __CHECK_STYLES__: JSON.stringify(!release), __LINES_WORKER__: JSON.stringify(workers.lines), __BUILDINGS_WORKER__: JSON.stringify(workers.buildings),
      __PLATFORMS_WORKER__: JSON.stringify(workers.platforms), __PPOCR_WORKER__: JSON.stringify(workers.ppocr), ...data },
  });
  const meta = result.metafile.outputs;
  // three.js's addons the modules import (published with three.js: LIBRARIES)
  for (const out of Object.values(meta)) for (const i of out.imports) if (i.external && i.path.startsWith('three/addons/')) addons.add(i.path.slice('three/addons/'.length));
  const name = (f: string) => served(path.join(ROOT, f));
  const statics = (f: string) => meta[f].imports.filter((i) => i.kind === 'import-statement' && !i.external).map((i) => i.path);
  for (const [file, out] of Object.entries(meta)) {
    if (!out.entryPoint) continue;
    // every file it imports, and what those import in turn: all of them are needed before it can run
    const imports: string[] = [], seen = new Set<string>();
    const walk = (f: string) => { for (const i of statics(f)) if (!seen.has(i)) { seen.add(i); imports.push(name(i)); walk(i); } };
    walk(file);
    // every file it can load (with import() too), and the files each imports
    const graph: Record<string, string[]> = {};
    const reach = (f: string) => {
      if (graph[name(f)]) return;
      graph[name(f)] = statics(f).map(name);
      for (const i of meta[f].imports) if (!i.external && (i.kind === 'import-statement' || i.kind === 'dynamic-import')) reach(i.path);
    };
    reach(file);
    built.set(out.entryPoint, { file: name(file), imports, graph });
    if (ENTRIES.includes(out.entryPoint)) {
      const inputs = [file, ...seen].flatMap((f) => Object.keys(meta[f].inputs));
      checkAddons(out.entryPoint, inputs);
      if (out.entryPoint === 'src/main.ts') checkEngineClient(out.entryPoint, inputs);
    }
  }
  checkLoads(result.outputFiles, new Set(Object.keys(meta).map(name)), release);
  return outputs(result.outputFiles).map((m) => (m.file.endsWith('.js') ? { file: m.file, content: localMapLibre(m.file, m.content, maplibreDir) } : m));
}

/** What the bundle's files import MapLibre by before localMapLibre(): MAPLIBRE_URL with the folder `dir`. */
const maplibreStandIn = (dir: string) => `${MAPLIBRE_URL}#${dir}`;

/**
 * A file of the bundle with its imports of MapLibre (maplibreStandIn()) naming the published folder instead, the way from
 * where the file is (./maplibre-<hash>/… from main-<hash>.js, ../maplibre-<hash>/… from chunks/). The address is
 * shorter: spaces after it keep every column of the line where it was, so the source maps stay right.
 */
function localMapLibre(file: string, content: string | Uint8Array, dir: string): string | Uint8Array {
  const text = typeof content === 'string' ? content : Buffer.from(content).toString('utf8');
  const standIn = maplibreStandIn(dir);
  if (!text.includes(standIn)) return content;
  let local = path.posix.relative(path.posix.dirname(file), `${dir}/maplibre-gl.mjs`);
  if (!local.startsWith('.')) local = './' + local;
  if (local.length > standIn.length) throw new Error(`${file}: MapLibre's address ${local} is longer than ${standIn}`);
  return Buffer.from(text.split(`"${standIn}"`).join(`"${local}"${' '.repeat(standIn.length - local.length)}`), 'utf8');
}

/** The libraries' folders as made last (by their files' times): `npm run dev` reads the 25 MB again only when they change. */
const librariesMade = new Map<string, { sources: string; dir: string; made: Made[] }>();
/** A library's files (LIBRARIES) in a folder named by their content: <name>-<hash>/. */
function libraryFiles(name: string, files: LibraryFile[]): { dir: string; made: Made[] } {
  const sources = files.map(([f, from]) => `${f}:${fs.statSync(path.join(ROOT, 'node_modules', from)).mtimeMs}`).join();
  const last = librariesMade.get(name);
  if (last?.sources === sources) return last;
  const read = files.map(([f, from]) => [f, fs.readFileSync(path.join(ROOT, 'node_modules', from))] as const);
  const hash = crypto.createHash('sha256');
  for (const [f, content] of read) hash.update(f + '\0').update(content).update('\0');
  const dir = `${name}-${hash.digest('hex').slice(0, 10)}`; // (10 hex digits: src/sw/sw.ts knows the folders by them)
  const made = { sources, dir, made: read.map(([f, content]): Made => ({ file: `${dir}/${f}`, content })) };
  librariesMade.set(name, made);
  return made;
}

/** three.js's addons `wanted` (paths under examples/jsm/), with the addons' files they import in turn. */
function threeAddons(wanted: Set<string>): string[] {
  const all = new Set<string>(), todo = [...wanted];
  while (todo.length) {
    const f = todo.pop()!;
    if (all.has(f)) continue;
    all.add(f);
    const code = fs.readFileSync(path.join(ROOT, 'node_modules/three/examples/jsm', f), 'utf8');
    for (const [, spec] of code.matchAll(/\b(?:from|import)\s*\(?\s*['"]([^'"]+)['"]/g)) {
      if (spec.startsWith('.')) todo.push(path.posix.normalize(path.posix.join(path.posix.dirname(f), spec)));
      else if (spec.startsWith('three/addons/')) todo.push(spec.slice('three/addons/'.length));
      else if (spec !== 'three') throw new Error(`three/addons/${f} imports ${spec}, which the pages' import map does not have`);
    }
  }
  return [...all].sort();
}

/**
 * An add-on's code (src/extensions/<id>/, all but its manifest.ts) reaches a page only when the add-on is loaded:
 * none of it may be in what a page's script imports as it starts (docs/extensions.md). `inputs`: the source files
 * of the entry's file and of every file it imports.
 */
function checkAddons(entry: string, inputs: string[]): void {
  const bad = [...new Set(inputs.filter((f) => /^src\/extensions\/[^/]+\/(?!manifest\.ts$)/.test(f)))];
  if (bad.length) throw new Error(`${entry} imports add-on code as it starts (only an add-on's manifest.ts may be): ${bad.join(', ')}`);
}

/**
 * The engine's client (src/engine-rpc.ts: Connect, protobuf's runtime, the schema's descriptors) loads after the
 * app's first map view (src/engine.ts): none of it may be in what the app's script imports as it starts. Any import
 * of them by a module the page starts with brings them all along, even an unused one (the bundler loads every module
 * it can reach): docs/development.md, "The order things start in".
 */
function checkEngineClient(entry: string, inputs: string[]): void {
  const bad = [...new Set(inputs.filter((f) => /^(src\/gen\/kante\/v1\/engine_pb\.js|node_modules\/@(bufbuild\/protobuf|connectrpc\/connect(-web)?)\/)/.test(f)))];
  if (bad.length) throw new Error(`${entry} imports the engine's client as it starts (src/engine-rpc.ts loads it later): ${bad.join(', ')}`);
}

/**
 * Every import() of a file of the bundle goes through load() (src/lazy.ts), in the shape it reads:
 * `load(import.meta.url, () => import("./chunks/x-<hash>.js"))`. Anything else would load without it (and stay
 * broken after one failed download), so the build stops. In a release (minified) load() has another name
 * (`Xe(import.meta.url,()=>import("./chunks/x-<hash>.js"))`): there any name is taken in that shape.
 */
function checkLoads(files: esbuild.OutputFile[], made: Set<string>, release: boolean): void {
  const call = release ? /[\w$]\(import\.meta\.url,\(\)=>$/ : /\bload\d*\(import\.meta\.url, \(\) => $/;
  for (const f of files) {
    if (!f.path.endsWith('.js')) continue;
    for (const m of f.text.matchAll(/\bimport\(\s*(["'])([^"']+)\1\s*\)/g)) {
      const target = served(path.resolve(path.dirname(f.path), m[2]));
      const before = f.text.slice(Math.max(0, m.index! - 60), m.index);
      if (!made.has(target)) continue; // not a file of the bundle (the import map's three.js)
      if (!call.test(before) || f.text[m.index! + m[0].length] !== ')') {
        throw new Error(`${served(f.path)}: import("${m[2]}") is not loaded through load(import.meta.url, () => import(…)) (src/lazy.ts)`);
      }
    }
  }
}

/**
 * A plain script (no import or export at run time), with what it imports written into it: for a page to have in it,
 * or (`name`) as dist/<name>.js with its source map.
 */
function classicScript(release: boolean, source: string, name?: string, define: Record<string, string> = {}) {
  return buildSync({
    ...output(release), absWorkingDir: ROOT, entryPoints: [source], bundle: true, format: 'iife', external: EXTERNAL, alias: ALIAS, write: false, define,
    // as they have always run: not in strict mode (esbuild would add "use strict", tsconfig.json being strict)
    tsconfigRaw: { compilerOptions: { alwaysStrict: false } },
    ...(name ? { outdir: DIST, entryNames: name, sourcemap: true, metafile: true } : {}),
  });
}

/**
 * A plain script as a file of dist/ with its source map: named by its content (src/translate.ts →
 * translate-<hash>.js; a page and the scripts and workers it loads are of one build) unless `name` says otherwise.
 */
function scriptFile(release: boolean, source: string, name = '[name]-[hash]', define: Record<string, string> = {}): { file: string; made: Made[] } {
  const result = classicScript(release, source, name, define);
  const [file] = Object.keys(result.metafile!.outputs).filter((f) => f.endsWith('.js'));
  return { file: served(path.join(ROOT, file)), made: outputs(result.outputFiles!) };
}

/** The scripts of SCRIPTS: dist/<name>-<hash>.js (knowing the names of NAMED_DATA and NAMED_DIRS: `define`) */
function classicScripts(release: boolean, built: Built, define: Record<string, string>): Made[] {
  return SCRIPTS.flatMap((source) => {
    const { file, made } = scriptFile(release, source, undefined, define);
    built.set(source, { file, imports: [] });
    return made;
  });
}

/**
 * A module of ENTRIES as a page loads it: the file, the files it imports fetched alongside, and the files it can
 * load later with what each imports (for src/lazy.ts and src/inline/updated.ts), all relative to the page.
 */
function moduleTags(b: { file: string; imports: string[]; graph?: Record<string, string[]> }, indent: string, page: string, attributes: string): string {
  const up = '../'.repeat(page.split('/').length - 1); // pages in folders (demo/index.html)
  const graph = Object.fromEntries(Object.entries(b.graph || {}).map(([f, i]) => [up + f, i.map((x) => up + x)]));
  return [`${indent}<script type="application/json" id="bundle-files">${JSON.stringify(graph)}</script>`,
    ...b.imports.map((f) => `${indent}<link rel="modulepreload" href="${up}${f}" />`), `${indent}<script${attributes} src="${up}${b.file}"></script>`].join('\n');
}

/** A build marker's script written into the page (with the names of NAMED_DATA and NAMED_DIRS and of the platforms'
 *  worker, as the modules have them). */
function inlineScript(release: boolean, source: string, define: Record<string, string>): string {
  const code = classicScript(release, source, undefined, define).outputFiles![0].text;
  const end = code.search(/<\/script/i);
  if (end >= 0) {
    const line = code.slice(0, end).split('\n').length;
    throw new Error(`${source}: "</script" (line ${line} of the script) would end the <script> in the page. Write it as '<\\/script'.`);
  }
  return code.endsWith('\n') ? code : code + '\n';
}

/** A page with the scripts its build markers name: a module or plain script by its file, anything else written in. */
function buildPage(release: boolean, config: boolean, page: string, built: Built, define: Record<string, string>, dirs: Record<string, string>): Made {
  let html = fs.readFileSync(path.join(ROOT, page), 'utf8');
  // the stylesheet and the preloads of MapLibre and its worker must be of the version the bundle imports (the worker's
  // address as MapLibre asks for it: ?v=<version>)
  for (const [, v, worker, w] of html.matchAll(/maplibre-gl@([\w.-]+)\/dist\/maplibre-gl(?:\.css|\.mjs|(-worker\.mjs)(?:\?v=([\w.-]+))?)/g)) {
    if (v !== MAPLIBRE_VERSION) throw new Error(`${page}: maplibre-gl@${v}, but ${MAPLIBRE_VERSION} is installed (package.json)`);
    if (worker && w !== MAPLIBRE_VERSION) throw new Error(`${page}: MapLibre's worker as ?v=${w ?? '(none)'}, but MapLibre asks for it as ?v=${MAPLIBRE_VERSION}`);
  }
  const up = '../'.repeat(page.split('/').length - 1);
  // MapLibre's files as the site publishes them (LIBRARIES), from the page
  html = html.split(MAPLIBRE_CDN).join(`${up}${dirs.maplibre}/`);
  // three.js in the import map, the same way: the version installed, its folder (an import map's address starts with
  // ./ or ../ to be one; resolved against the page's, so it works under any path the site is served at)
  for (const [, v] of html.matchAll(/unpkg\.com\/three@([\w.-]+)\//g)) {
    if (v !== THREE_VERSION) throw new Error(`${page}: three@${v}, but ${THREE_VERSION} is installed (package.json)`);
  }
  const three = `https://unpkg.com/three@${THREE_VERSION}/`;
  html = html.split(`${three}build/three.module.min.js`).join(`${up || './'}${dirs.three}/three.module.min.js`)
    .split(`${three}examples/jsm/`).join(`${up || './'}${dirs.three}/addons/`);
  // the data scripts the page names by their address in the repository: by their content (NAMED_DATA `page`)
  for (const d of NAMED_DATA) {
    if (!d.page) continue;
    const file = JSON.parse(define[d.define]) as string;
    // (the service worker keeps them with the app's code by this name: src/sw/names.ts)
    if (!STATION_INDEX.test(file)) throw new Error(`${d.page} is published as ${file}, which src/sw/names.ts STATION_INDEX does not match`);
    html = html.split(`src="${d.page}"`).join(`src="${up}${file}"`);
  }
  // a script of a file the release does not publish (a local config.js: not on the site, it would be a 404 on every
  // start), but config.js unless --no-config: a release for an app package gets its config.js after the build
  if (release) {
    html = html.replace(/^[ \t]*<script\b[^>]*\ssrc="([\w.-]+)"[^>]*><\/script>[ \t]*\r?\n/gm,
      (tag, file: string) => (notReleased(file) && !(config && file === 'config.js') ? '' : tag));
  }
  if (release) html = slimPage(html);
  const made = html.replace(MARKER, (_line, indent: string, source: string, attributes: string) => {
    const b = built.get(source);
    if (ENTRIES.includes(source)) return moduleTags(b!, indent, page, attributes);
    if (SCRIPTS.includes(source)) return `${indent}<script${attributes} src="${'../'.repeat(page.split('/').length - 1)}${b!.file}"></script>`;
    return `${indent}<script${attributes}>\n${inlineScript(release, source, define)}${indent}</script>`;
  });
  if (page === 'index.html') checkOfflineMarks(page, made);
  return { file: page, content: made };
}

/**
 * The page the service worker keeps for a start without a connection names its plain scripts and stylesheets of the
 * site (those that keep their names) so that markCopy() in src/sw/sw.ts can mark them: <script … src="x"> and
 * <link … rel="stylesheet" … href="x">, in double quotes, rel before href, without a query. Else the build stops.
 */
function checkOfflineMarks(page: string, html: string): void {
  for (const [tag] of html.matchAll(/<(?:script|link)\b[^>]*>/gi)) {
    const script = /^<script/i.test(tag), sheet = /\srel=["']?stylesheet/i.test(tag);
    if (!script && !sheet) continue;
    const ref = /\s(?:src|href)=["']?([^"'\s>]+)/i.exec(tag)?.[1];
    // another site's, or a file the worker keeps with the app's code (named by its content, a library's folder): never marked
    if (!ref || /^(?:[a-z]+:|\/\/)/i.test(ref) || /-[A-Z2-7]{8}\.js$/.test(ref) || STATION_INDEX.test(ref) || LIBRARY_DIR.test(ref)) continue;
    const marked = script ? /^<script\b[^>]*\ssrc="[^"?#]+"/.test(tag) : /^<link\b[^>]*\srel="stylesheet"[^>]*\shref="[^"?#]+"/.test(tag);
    if (!marked) {
      throw new Error(`${page}: ${tag} would not be marked in the service worker's offline copy (src/sw/sw.ts markCopy()): `
        + 'write it as <script src="…"> or <link rel="stylesheet" href="…">, in double quotes, without a query');
    }
  }
}

/**
 * A page as a release publishes it: its <style>s minified (index.html's is three quarters of the page), and the lines
 * that hold only a comment left out (not the build markers, which are replaced next). The rest stays as written:
 * whitespace between elements can show (inline elements, `white-space: pre-wrap`) and saves little once zipped.
 * A comment is taken only up to its own "-->", never across the markup to a later one.
 */
function slimPage(html: string): string {
  return html.replace(/(<style>)([\s\S]*?)(<\/style>)/g, (_, open: string, css: string, close: string) => open + minifyCss(css) + close)
    .replace(/^[ \t]*<!--(?! build: )(?:(?!-->)[\s\S])*-->[ \t]*\r?\n/gm, '');
}

/** A stylesheet minified, as a release publishes it. */
function minifyCss(css: string): string {
  try { return esbuild.transformSync(css, { ...output(true), loader: 'css' }).code.trimEnd(); } catch (e) { throw failed(e); }
}

/**
 * Copy a file unless dist/ already has it unchanged (same size, not older); its folder is there. Where the disk can
 * (APFS, Btrfs), the copy is a clone that shares the file's blocks until one of them changes: no bytes are copied.
 */
function copy(from: string, to: string): void {
  const a = fs.statSync(from);
  const b = fs.statSync(to, { throwIfNoEntry: false });
  if (b && b.size === a.size && b.mtimeMs >= a.mtimeMs) return;
  fs.copyFileSync(from, to, fs.constants.COPYFILE_FICLONE);
}

function copyDir(from: string, to: string): void {
  fs.mkdirSync(to, { recursive: true });
  for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
    const a = path.join(from, entry.name), b = path.join(to, entry.name);
    if (entry.isDirectory()) copyDir(a, b);
    else copy(a, b);
  }
}

/** The files served as they are: the stylesheets, scripts and manifest in the repository root, STATIC_DIRS and DEMO. */
export function copyStatic(release: boolean): void {
  for (const f of fs.readdirSync(ROOT).filter((f) => /\.(css|js|webmanifest)$/.test(f) && !(release && notReleased(f)) && !fromNamedData(f))) {
    // a release minifies the stylesheets; the data scripts stay as they are (minified, they are only a few percent
    // smaller once zipped)
    if (release && f.endsWith('.css')) fs.writeFileSync(path.join(DIST, f), minifyCss(fs.readFileSync(path.join(ROOT, f), 'utf8')) + '\n');
    else copy(path.join(ROOT, f), path.join(DIST, f));
  }
  for (const d of STATIC_DIRS) copyDir(path.join(ROOT, d), path.join(DIST, d));
  fs.mkdirSync(path.join(DIST, 'demo'), { recursive: true });
  for (const f of DEMO) copy(path.join(ROOT, f), path.join(DIST, f));
}

/** The station layouts' packs (stations3d/layouts/<first five digits>.json, up to 60 stations each). */
function layoutPackFiles(): string[] {
  return fs.readdirSync(path.join(ROOT, 'stations3d/layouts')).filter((f) => /^\d{5}\.json$/.test(f)).sort().map((f) => `stations3d/layouts/${f}`);
}
/** The station layouts a file a station (<uic>.json), in the form of a pack with only that station. */
function stationLayoutFiles(): Map<string, string> {
  const out = new Map<string, string>();
  for (const f of layoutPackFiles()) {
    const pack = JSON.parse(fs.readFileSync(path.join(ROOT, f), 'utf8')) as { stations: Record<string, unknown> };
    for (const uic of Object.keys(pack.stations)) out.set(uic + '.json', stationLayoutFile(pack, uic));
  }
  return out;
}
/** One station of a layout pack, as a pack of its own. */
export function stationLayoutFile(pack: { stations: Record<string, unknown> }, uic: string): string {
  return JSON.stringify({ ...pack, stations: { [uic]: pack.stations[uic] } });
}

/** platforms.js packed (src/platform-pack.ts) and zipped: scripts/pack-platforms.mts, in a process of its own. */
export function platformsBin(): Buffer {
  return execFileSync(process.execPath, [path.join(ROOT, 'scripts/pack-platforms.mts')], { maxBuffer: 1 << 26 });
}

/** The keys of the stations' buildings (data/station-buildings.json, tools/build_station_buildings.py: buildingKey()),
 *  sorted, as little-endian float64s. */
export function stationBuildingsBin(): Buffer {
  const file = JSON.parse(fs.readFileSync(path.join(ROOT, 'data/station-buildings.json'), 'utf8'));
  const ids = Object.values(file.stations as Record<string, string[]>).flat();
  const keys = [...new Set(ids.map((id) => buildingKey(id)).filter((k) => k > 0))].sort((a, b) => a - b);
  return Buffer.from(new Float64Array(keys).buffer);
}

/** NAMED_DATA's files as made last (by the times of their sources): `npm run dev` makes one again only when they change. */
const namedMade = new Map<string, { sources: string; made: Made }>();
/** NAMED_DIRS' folders as made last, the same way. */
const dirsMade = new Map<string, { sources: string; dir: string; made: Made[] }>();
/** NAMED_DATA and NAMED_DIRS as files named by their content, and their names for the modules (esbuild's define). */
function namedData(): { made: Made[]; define: Record<string, string> } {
  const made: Made[] = [], define: Record<string, string> = {};
  for (const d of NAMED_DATA) {
    const sources = d.from.map((f) => fs.statSync(path.join(ROOT, f)).mtimeMs).join();
    let last = namedMade.get(d.file);
    if (last?.sources !== sources) {
      const content = d.make();
      const hash = crypto.createHash('sha256').update(content).digest('hex').slice(0, 10);
      last = { sources, made: { file: d.file.replace(/(\.[a-z]+)$/, `-${hash}$1`), content } };
      namedMade.set(d.file, last);
    }
    made.push(last.made);
    define[d.define] = JSON.stringify(last.made.file);
  }
  for (const d of NAMED_DIRS) {
    const sources = d.from().map((f) => fs.statSync(path.join(ROOT, f)).mtimeMs).join();
    let last = dirsMade.get(d.dir);
    if (last?.sources !== sources) {
      const files = [...d.make()].sort(([a], [b]) => (a < b ? -1 : 1));
      const hash = crypto.createHash('sha256');
      for (const [name, content] of files) hash.update(name + '\0' + content + '\0');
      const dir = `${d.dir}-${hash.digest('hex').slice(0, 10)}`;
      last = { sources, dir, made: files.map(([name, content]) => ({ file: `${dir}/${name}`, content })) };
      dirsMade.set(d.dir, last);
    }
    made.push(...last.made);
    define[d.define] = JSON.stringify(last.dir);
  }
  return { made, define };
}

/**
 * Everything made from src/: the bundle, the plain scripts and the pages that load them. All of it is made first and
 * only then written, so a build that fails (a syntax error while `npm run dev` runs) leaves the last one as it was.
 */
export function buildScripts(release = false): void {
  writeScripts(makeScripts(release));
}
/** `config`: whether the pages of a release name config.js (not with --no-config); a local build's always do. */
export function makeScripts(release: boolean, config = true): Made[] {
  const built: Built = new Map();
  const lines = scriptFile(release, LINES_WORKER), buildings = scriptFile(release, BUILDINGS_WORKER), platforms = scriptFile(release, PLATFORMS_WORKER);
  const ppocr = scriptFile(release, PPOCR_WORKER);
  // the service worker as dist/sw.js: the browser knows it by its address, so the name has no hash
  const sw = scriptFile(release, SERVICE_WORKER, 'sw');
  const data = namedData(), addons = new Set<string>();
  // the libraries' folders the modules load from (LIBRARIES' `define`) are named by the libraries' files alone: known
  // before the bundle is made, but for three.js's (its addons are those the bundle imports), which only the pages name
  const dirs: Record<string, string> = {}, libs: Made[] = [];
  const library = (l: (typeof LIBRARIES)[number]) => { const { dir, made } = libraryFiles(l.name, l.files(addons)); dirs[l.name] = dir; libs.push(...made); };
  for (const l of LIBRARIES) if (l.name !== 'three') library(l);
  const define = { ...data.define, ...Object.fromEntries(LIBRARIES.filter((l) => l.define).map((l) => [l.define!, JSON.stringify(dirs[l.name] + '/')])) };
  const scripts = bundle(release, built, { lines: lines.file, buildings: buildings.file, platforms: platforms.file, ppocr: ppocr.file }, define, dirs.maplibre, addons);
  library(LIBRARIES.find((l) => l.name === 'three')!);
  const made = [...scripts, ...libs, ...data.made,
    ...lines.made, ...buildings.made, ...platforms.made, ...ppocr.made, ...classicScripts(release, built, data.define), ...sw.made,
    // the pages in the repository root, and the demo page
    ...[...fs.readdirSync(ROOT).filter((f) => f.endsWith('.html') && !(release && notReleased(f))), DEMO_PAGE].map((p) => buildPage(release, config, p, built, { ...data.define, __PLATFORMS_WORKER__: JSON.stringify(platforms.file) }, dirs))];
  checkNoCdn(made);
  if (release) checkPublished(made, config);
  return made;
}

/** Whether a release publishes `file` (a path in dist/): made by makeScripts() (`made`), or copied (copyStatic()). */
export function published(file: string, made: Set<string>): boolean {
  if (made.has(file) || DEMO.includes(file)) return true;
  if (!file.includes('/')) return /\.(css|js|webmanifest)$/.test(file) && !notReleased(file) && !fromNamedData(file) && fs.existsSync(path.join(ROOT, file));
  return STATIC_DIRS.some((d) => file.startsWith(d + '/')) && fs.statSync(path.join(ROOT, file), { throwIfNoEntry: false })?.isFile() === true;
}
/**
 * Every script and stylesheet a released page names on the site is published: a name otherwise would be a 404 on
 * every start. Only config.js may be missing, when the pages name it (`config`: one is put into dist/ after the build).
 */
function checkPublished(made: Made[], config: boolean): void {
  const files = new Set(made.map((m) => m.file));
  for (const { file: page, content } of made) {
    if (!page.endsWith('.html')) continue;
    const html = typeof content === 'string' ? content : Buffer.from(content).toString('utf8');
    for (const [tag] of html.matchAll(/<(?:script|link)\b[^>]*>/g)) {
      const ref = /\s(?:src|href)="([^"]+)"/.exec(tag)?.[1];
      if (!ref || /^(?:[a-z]+:|\/\/|#)/i.test(ref)) continue;
      const file = path.posix.normalize(path.posix.join(path.posix.dirname(page), ref.replace(/[?#].*$/, '')));
      if (config && file === 'config.js') continue;
      if (!published(file, files)) throw new Error(`${page}: ${tag} names ${file}, which the release does not publish`);
    }
  }
}

/** The sites the pages used to load libraries and models from. No script or page the build made may name one (an
 *  address written otherwise than the rewrites take: in single quotes, from a plain script), but in the libraries' own
 *  files: the page would load from there. */
const CDNS = ['//unpkg.com/', '//cdn.jsdelivr.net/', '//huggingface.co/'];
function checkNoCdn(made: Made[]): void {
  for (const { file, content } of made) {
    if (LIBRARY_DIR.test(file) || !/\.(js|html)$/.test(file)) continue;
    const text = typeof content === 'string' ? content : Buffer.from(content).toString('utf8');
    const cdn = CDNS.find((c) => text.includes(c));
    if (cdn) throw new Error(`${file} names ${cdn.slice(2, -1)}: the site publishes what the pages load (LIBRARIES; the models: scripts/models.mts). MapLibre and three.js: the build writes unpkg's addresses in the pages as their folders, and "${MAPLIBRE_URL}" in the bundle`);
  }
}

/** The models (scripts/models.mts) as dist/models/hf/…: downloaded first if they are not kept yet, in a process of
 *  its own (the build is synchronous). */
function copyModels(): void {
  execFileSync(process.execPath, [path.join(ROOT, 'scripts/models.mts')], { stdio: ['ignore', 'inherit', 'inherit'] });
  for (const m of models()) {
    const to = path.join(DIST, hfFile(m));
    fs.mkdirSync(path.dirname(to), { recursive: true });
    copy(cachedModel(m), to);
  }
}

/** Writes what makeScripts() made, and removes the files of the build before that are not among them. */
function writeScripts(made: Made[]): void {
  for (const { file, content } of made) {
    const out = path.join(DIST, file);
    // a library's file already there is that file (its folder is named by its content): not written again on every
    // rebuild of `npm run dev` (onnxruntime's is some 12 MB)
    if (written.has(file) && LIBRARY_DIR.test(file)) continue;
    fs.mkdirSync(path.dirname(out), { recursive: true });
    fs.writeFileSync(out, content);
  }
  const now = new Set(made.map((m) => m.file));
  for (const file of written) {
    if (now.has(file)) continue;
    fs.rmSync(path.join(DIST, file), { force: true });
    // a folder named by its content (maplibre-<hash>/, …-<hash>/) that is left empty goes too, with its folders
    // (three-<hash>/addons/controls/)
    const top = /^([^/]*-[0-9a-f]{10})\//.exec(file)?.[1] ?? /^(.*-[0-9a-f]{10})\/[^/]+$/.exec(file)?.[1];
    if (!top) continue;
    for (let dir = path.dirname(path.join(DIST, file)); dir.startsWith(path.join(DIST, top)); dir = path.dirname(dir)) {
      try { fs.rmdirSync(dir); } catch { break; /* not empty */ }
    }
  }
  written = now;
}

export function build({ release = false, clean = release, config = true }: { release?: boolean; clean?: boolean; config?: boolean } = {}): void {
  const made = makeScripts(release, config); // first: a build that fails leaves dist/ as it was, also when it would clean
  if (clean) { fs.rmSync(DIST, { recursive: true, force: true }); written = new Set(); }
  fs.mkdirSync(DIST, { recursive: true });
  copyStatic(release);
  copyModels();
  writeScripts(made);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const release = process.argv.includes('--release'), config = !process.argv.includes('--no-config');
  const started = Date.now();
  try {
    build({ release, clean: true, config });
    console.log(`dist/ built in ${Date.now() - started} ms${release ? ' (release)' : ''}`);
  } catch (e) {
    console.error(e instanceof Error ? e.message : e);
    process.exit(1);
  }
}
