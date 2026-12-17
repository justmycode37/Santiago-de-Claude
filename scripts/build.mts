// Builds the site into dist/: node scripts/build.mts [--release | --pack-platforms]
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import zlib from 'node:zlib';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';
import { cached as cachedModel, models } from './models.mts';
import { hfFile } from '../src/util.ts';
import { buildingKey } from '../src/building-tiles.ts';

export const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
export const DIST = path.join(ROOT, 'dist');
export const SRC = path.join(ROOT, 'src');

const ENTRIES = ['src/main.ts', 'src/pages/scan-bench.ts', 'src/pages/station3d-solid.page.ts'];
const SCRIPTS = ['src/translate.ts'];
const WORKERS = {
  lines: 'src/app/lines-worker.ts',
  buildings: 'src/app/buildings-worker.ts',
  platforms: 'src/app/platforms-worker.ts',
  ppocr: 'src/ppocr-worker.ts',
} as const;
const SERVICE_WORKER = 'src/sw/sw.ts';

const pkgVer = (p: string) => (JSON.parse(fs.readFileSync(path.join(ROOT, 'node_modules', p, 'package.json'), 'utf8')) as { version: string }).version;
const MAPLIBRE_VERSION = pkgVer('maplibre-gl');
const MAPLIBRE_CDN = `https://unpkg.com/maplibre-gl@${MAPLIBRE_VERSION}/dist/`;
const MAPLIBRE_URL = `${MAPLIBRE_CDN}maplibre-gl.mjs`;
const THREE_VERSION = pkgVer('three');
const EXTERNAL = ['three', 'three/addons/*', MAPLIBRE_URL];
const ALIAS = { 'maplibre-gl': MAPLIBRE_URL };

type LibraryFile = [published: string, source: string];
const LIBRARIES: { name: string; define?: string; files: (addons: Set<string>) => LibraryFile[] }[] = [
  { name: 'maplibre', files: () => ['maplibre-gl.mjs', 'maplibre-gl.mjs.map', 'maplibre-gl-worker.mjs', 'maplibre-gl-worker.mjs.map', 'maplibre-gl.css']
    .map((f) => [f, `maplibre-gl/dist/${f}`]) },
  { name: 'three', files: (addons) => [['three.module.min.js', 'three/build/three.module.min.js'],
    ...threeAddons(addons).map((f): LibraryFile => [`addons/${f}`, `three/examples/jsm/${f}`])] },
  { name: 'ort', define: '__ORT_DIST__', files: () => ['ort.wasm.min.js', 'ort.wasm.min.js.map', 'ort-wasm-simd-threaded.mjs', 'ort-wasm-simd-threaded.wasm']
    .map((f) => [f, `onnxruntime-web/dist/${f}`]) },
];
const LIBRARY_DIR = new RegExp(`(^|/)(?:${LIBRARIES.map((l) => l.name).join('|')})-[0-9a-f]{10}/`);
const MARKER = /^([ \t]*)<!-- build: (src\/[\w./-]+)((?: [a-z]+="[^"]*")*) -->[ \t]*$/gm;
export const STATIC_DIRS = ['icons', 'event-images', 'stop-images', 'stations3d', 'models', 'map-places', 'bridges', 'ski', 'mtb', 'profile-website'];
const DEMO_PAGE = 'demo/index.html';
const DEMO = ['demo/opening.jpg', 'demo/santiago.mp4', 'demo/play-1e5ef0e1b62a.mp4'];
const notReleased = (file: string) => /-dev\.html$/.test(file) || file === 'config.example.js' || file === 'config.js';
const DRACO_JS = 'node_modules/draco3d/draco_decoder_nodejs.js';
const DRACO_WASM = 'node_modules/draco3d/draco_decoder.wasm';

const NAMED_DATA: { file: string; define: string; from: string[]; make: () => Buffer }[] = [
  { file: 'platforms.bin', define: '__PLATFORMS__', from: ['platforms.js', 'src/platform-pack.ts'], make: platformsBin },
  { file: 'shelter.js', define: '__SHELTER__', from: ['shelter.js'], make: () => fs.readFileSync(path.join(ROOT, 'shelter.js')) },
  { file: 'draco-decoder.js', define: '__DRACO_JS__', from: [DRACO_JS], make: () => fs.readFileSync(path.join(ROOT, DRACO_JS)) },
  { file: 'draco-decoder.wasm', define: '__DRACO_WASM__', from: [DRACO_WASM], make: () => fs.readFileSync(path.join(ROOT, DRACO_WASM)) },
  { file: 'station-buildings.bin', define: '__STATION_BUILDINGS__', from: ['data/station-buildings.json'], make: stationBuildingsBin },
];
const fromNamedData = (file: string) => NAMED_DATA.some((d) => d.from.includes(file));

const NAMED_DIRS: { dir: string; define: string; from: () => string[]; make: () => Map<string, string> }[] = [
  { dir: 'stations3d/layouts', define: '__STATION_LAYOUTS__', from: layoutPackFiles, make: stationLayoutFiles },
  { dir: 'i18n', define: '__I18N__', from: i18nFiles,
    make: () => new Map(i18nFiles().map((f) => [path.basename(f), JSON.stringify(JSON.parse(fs.readFileSync(path.join(ROOT, f), 'utf8')))])) },
];

function i18nFiles(): string[] {
  const dir = path.join(ROOT, 'src/i18n');
  return fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => /^[a-z]{2}\.json$/.test(f)).sort().map((f) => `src/i18n/${f}`) : [];
}

const web = (file: string) => file.split(path.sep).join('/');
const OUTPUT = { target: 'esnext', charset: 'utf8', logLevel: 'silent' } as const;
const output = (release: boolean) => ({ ...OUTPUT, minify: release });

function failed(e: unknown): Error {
  const errors = (e as esbuild.BuildFailure).errors;
  if (!errors) return e instanceof Error ? e : new Error(String(e));
  return new Error(errors.map((m) => (m.location ? `${m.location.file}:${m.location.line}:${m.location.column}: ` : '') + m.text).join('\n'), { cause: e });
}
function buildSync<T extends esbuild.BuildOptions>(options: esbuild.SameShape<esbuild.BuildOptions, T>): esbuild.BuildResult<T> {
  try { return esbuild.buildSync(options); } catch (e) { throw failed(e); }
}

interface Made { file: string; content: string | Uint8Array }
type Built = Map<string, { file: string; imports: string[]; graph?: Record<string, string[]> }>;
let written = new Set<string>();

const served = (file: string) => web(path.relative(DIST, file));
const outputs = (files: esbuild.OutputFile[]): Made[] => files.map((f) => ({ file: served(f.path), content: f.contents }));
const maplibreStandIn = (dir: string) => `${MAPLIBRE_URL}#${dir}`;

export function bundle(
  release: boolean,
  built: Built,
  workers: { lines: string; buildings: string; platforms: string; ppocr: string },
  data: Record<string, string>,
  maplibreDir: string,
  addons: Set<string>,
): Made[] {
  const standIn = maplibreStandIn(maplibreDir);
  const result = buildSync({
    ...output(release), absWorkingDir: ROOT, entryPoints: ENTRIES, bundle: true, splitting: true, format: 'esm',
    outdir: DIST, outbase: SRC, entryNames: '[dir]/[name]-[hash]', chunkNames: 'chunks/[name]-[hash]', sourcemap: true,
    external: [...EXTERNAL, standIn], alias: { ...ALIAS, 'maplibre-gl': standIn }, metafile: true, write: false,
    define: {
      __CHECK_STYLES__: JSON.stringify(!release), __LINES_WORKER__: JSON.stringify(workers.lines),
      __BUILDINGS_WORKER__: JSON.stringify(workers.buildings), __PLATFORMS_WORKER__: JSON.stringify(workers.platforms),
      __PPOCR_WORKER__: JSON.stringify(workers.ppocr), ...data,
    },
  });
  const meta = result.metafile.outputs;
  for (const out of Object.values(meta)) {
    for (const i of out.imports) if (i.external && i.path.startsWith('three/addons/')) addons.add(i.path.slice('three/addons/'.length));
  }
  const name = (f: string) => served(path.join(ROOT, f));
  const statics = (f: string) => meta[f].imports.filter((i) => i.kind === 'import-statement' && !i.external).map((i) => i.path);
  for (const [file, out] of Object.entries(meta)) {
    if (!out.entryPoint) continue;
    const imports: string[] = [];
    const seen = new Set<string>();
    const walk = (f: string) => {
      for (const i of statics(f)) if (!seen.has(i)) { seen.add(i); imports.push(name(i)); walk(i); }
    };
    walk(file);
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

function localMapLibre(file: string, content: string | Uint8Array, dir: string): string | Uint8Array {
  const text = typeof content === 'string' ? content : Buffer.from(content).toString('utf8');
  const standIn = maplibreStandIn(dir);
  if (!text.includes(standIn)) return content;
  let local = path.posix.relative(path.posix.dirname(file), `${dir}/maplibre-gl.mjs`);
  if (!local.startsWith('.')) local = './' + local;
  if (local.length > standIn.length) throw new Error(`${file}: MapLibre's address ${local} is longer than ${standIn}`);
  return Buffer.from(text.split(`"${standIn}"`).join(`"${local}"${' '.repeat(standIn.length - local.length)}`), 'utf8');
}

const librariesMade = new Map<string, { sources: string; dir: string; made: Made[] }>();
function libraryFiles(name: string, files: LibraryFile[]): { dir: string; made: Made[] } {
  const sources = files.map(([f, from]) => `${f}:${fs.statSync(path.join(ROOT, 'node_modules', from)).mtimeMs}`).join();
  const last = librariesMade.get(name);
  if (last?.sources === sources) return last;
  const read = files.map(([f, from]) => [f, fs.readFileSync(path.join(ROOT, 'node_modules', from))] as const);
  const hash = crypto.createHash('sha256');
  for (const [f, content] of read) hash.update(f + '\0').update(content).update('\0');
  const dir = `${name}-${hash.digest('hex').slice(0, 10)}`;
  const made = { sources, dir, made: read.map(([f, content]): Made => ({ file: `${dir}/${f}`, content })) };
  librariesMade.set(name, made);
  return made;
}

function threeAddons(wanted: Set<string>): string[] {
  const all = new Set<string>();
  const todo = [...wanted];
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

function checkAddons(entry: string, inputs: string[]): void {
  const bad = [...new Set(inputs.filter((f) => /^src\/extensions\/[^/]+\/(?!manifest\.ts$)/.test(f)))];
  if (bad.length) throw new Error(`${entry} imports add-on code as it starts (only an add-on's manifest.ts may be): ${bad.join(', ')}`);
}

function checkEngineClient(entry: string, inputs: string[]): void {
  const bad = [...new Set(inputs.filter((f) => /^(src\/gen\/kante\/v1\/engine_pb\.js|node_modules\/@(bufbuild\/protobuf|connectrpc\/connect(-web)?)\/)/.test(f)))];
  if (bad.length) throw new Error(`${entry} imports the engine's client as it starts (src/engine-rpc.ts loads it later): ${bad.join(', ')}`);
}

function checkLoads(files: esbuild.OutputFile[], made: Set<string>, release: boolean): void {
  const call = release ? /[\w$]\(import\.meta\.url,\(\)=>$/ : /\bload\d*\(import\.meta\.url, \(\) => $/;
  for (const f of files) {
    if (!f.path.endsWith('.js')) continue;
    for (const m of f.text.matchAll(/\bimport\(\s*(["'])([^"']+)\1\s*\)/g)) {
      const target = served(path.resolve(path.dirname(f.path), m[2]));
      const before = f.text.slice(Math.max(0, m.index! - 60), m.index);
      if (!made.has(target)) continue;
      if (!call.test(before) || f.text[m.index! + m[0].length] !== ')') {
        throw new Error(`${served(f.path)}: import("${m[2]}") is not loaded through load(import.meta.url, () => import(…)) (src/lazy.ts)`);
      }
    }
  }
}

function classicScript(release: boolean, source: string, name?: string, define: Record<string, string> = {}) {
  return buildSync({
    ...output(release), absWorkingDir: ROOT, entryPoints: [source], bundle: true, format: 'iife',
    external: EXTERNAL, alias: ALIAS, write: false, define,
    tsconfigRaw: { compilerOptions: { alwaysStrict: false } },
    ...(name ? { outdir: DIST, entryNames: name, sourcemap: true, metafile: true } : {}),
  });
}

function scriptFile(release: boolean, source: string, name = '[name]-[hash]', define: Record<string, string> = {}): { file: string; made: Made[] } {
  const result = classicScript(release, source, name, define);
  const [file] = Object.keys(result.metafile!.outputs).filter((f) => f.endsWith('.js'));
  return { file: served(path.join(ROOT, file)), made: outputs(result.outputFiles!) };
}

function classicScripts(release: boolean, built: Built, define: Record<string, string>): Made[] {
  return SCRIPTS.flatMap((source) => {
    const { file, made } = scriptFile(release, source, undefined, define);
    built.set(source, { file, imports: [] });
    return made;
  });
}

function moduleTags(b: { file: string; imports: string[]; graph?: Record<string, string[]> }, indent: string, page: string, attributes: string): string {
  const up = '../'.repeat(page.split('/').length - 1);
  const graph = Object.fromEntries(Object.entries(b.graph || {}).map(([f, i]) => [up + f, i.map((x) => up + x)]));
  return [
    `${indent}<script type="application/json" id="bundle-files">${JSON.stringify(graph)}</script>`,
    ...b.imports.map((f) => `${indent}<link rel="modulepreload" href="${up}${f}" />`),
    `${indent}<script${attributes} src="${up}${b.file}"></script>`,
  ].join('\n');
}

function inlineScript(release: boolean, source: string, define: Record<string, string>): string {
  const code = classicScript(release, source, undefined, define).outputFiles![0].text;
  const end = code.search(/<\/script/i);
  if (end >= 0) {
    const line = code.slice(0, end).split('\n').length;
    throw new Error(`${source}: "</script" (line ${line} of the script) would end the <script> in the page. Write it as '<\\/script'.`);
  }
  return code.endsWith('\n') ? code : code + '\n';
}

function buildPage(release: boolean, page: string, built: Built, define: Record<string, string>, dirs: Record<string, string>): Made {
  let html = fs.readFileSync(path.join(ROOT, page), 'utf8');
  for (const [, v, worker, w] of html.matchAll(/maplibre-gl@([\w.-]+)\/dist\/maplibre-gl(?:\.css|\.mjs|(-worker\.mjs)(?:\?v=([\w.-]+))?)/g)) {
    if (v !== MAPLIBRE_VERSION) throw new Error(`${page}: maplibre-gl@${v}, but ${MAPLIBRE_VERSION} is installed (package.json)`);
    if (worker && w !== MAPLIBRE_VERSION) throw new Error(`${page}: MapLibre's worker as ?v=${w ?? '(none)'}, but MapLibre asks for it as ?v=${MAPLIBRE_VERSION}`);
  }
  const up = '../'.repeat(page.split('/').length - 1);
  html = html.split(MAPLIBRE_CDN).join(`${up}${dirs.maplibre}/`);
  for (const [, v] of html.matchAll(/unpkg\.com\/three@([\w.-]+)\//g)) {
    if (v !== THREE_VERSION) throw new Error(`${page}: three@${v}, but ${THREE_VERSION} is installed (package.json)`);
  }
  const three = `https://unpkg.com/three@${THREE_VERSION}/`;
  html = html.split(`${three}build/three.module.min.js`).join(`${up || './'}${dirs.three}/three.module.min.js`)
    .split(`${three}examples/jsm/`).join(`${up || './'}${dirs.three}/addons/`);
  if (release) html = slimPage(html);
  const made = html.replace(MARKER, (_line, indent: string, source: string, attributes: string) => {
    const b = built.get(source);
    if (ENTRIES.includes(source)) return moduleTags(b!, indent, page, attributes);
    if (SCRIPTS.includes(source)) return `${indent}<script${attributes} src="${up}${b!.file}"></script>`;
    return `${indent}<script${attributes}>\n${inlineScript(release, source, define)}${indent}</script>`;
  });
  if (page === 'index.html') checkOfflineMarks(page, made);
  return { file: page, content: made };
}

function checkOfflineMarks(page: string, html: string): void {
  for (const [tag] of html.matchAll(/<(?:script|link)\b[^>]*>/gi)) {
    const script = /^<script/i.test(tag);
    const sheet = /\srel=["']?stylesheet/i.test(tag);
    if (!script && !sheet) continue;
    const ref = /\s(?:src|href)=["']?([^"'\s>]+)/i.exec(tag)?.[1];
    if (!ref || /^(?:[a-z]+:|\/\/)/i.test(ref) || /-[A-Z2-7]{8}\.js$/.test(ref) || LIBRARY_DIR.test(ref)) continue;
    const marked = script ? /^<script\b[^>]*\ssrc="[^"?#]+"/.test(tag) : /^<link\b[^>]*\srel="stylesheet"[^>]*\shref="[^"?#]+"/.test(tag);
    if (!marked) {
      throw new Error(`${page}: ${tag} would not be marked in the service worker's offline copy (src/sw/sw.ts markCopy()): `
        + 'write it as <script src="…"> or <link rel="stylesheet" href="…">, in double quotes, without a query');
    }
  }
}

function slimPage(html: string): string {
  return html.replace(/(<style>)([\s\S]*?)(<\/style>)/g, (_, open: string, css: string, close: string) => open + minifyCss(css) + close)
    .replace(/^[ \t]*<!--(?! build: )(?:(?!-->)[\s\S])*-->[ \t]*\n/gm, '');
}

function minifyCss(css: string): string {
  try { return esbuild.transformSync(css, { ...output(true), loader: 'css' }).code.trimEnd(); } catch (e) { throw failed(e); }
}

function copy(from: string, to: string): void {
  const a = fs.statSync(from);
  const b = fs.statSync(to, { throwIfNoEntry: false });
  if (b && b.size === a.size && b.mtimeMs >= a.mtimeMs) return;
  fs.copyFileSync(from, to, fs.constants.COPYFILE_FICLONE);
}

function copyDir(from: string, to: string): void {
  fs.mkdirSync(to, { recursive: true });
  for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
    const a = path.join(from, entry.name);
    const b = path.join(to, entry.name);
    if (entry.isDirectory()) copyDir(a, b);
    else copy(a, b);
  }
}

export function copyStatic(release: boolean): void {
  for (const f of fs.readdirSync(ROOT).filter((f) => /\.(css|js|webmanifest)$/.test(f) && !(release && notReleased(f)) && !fromNamedData(f))) {
    if (release && f.endsWith('.css')) fs.writeFileSync(path.join(DIST, f), minifyCss(fs.readFileSync(path.join(ROOT, f), 'utf8')) + '\n');
    else copy(path.join(ROOT, f), path.join(DIST, f));
  }
  for (const d of STATIC_DIRS) copyDir(path.join(ROOT, d), path.join(DIST, d));
  fs.mkdirSync(path.join(DIST, 'demo'), { recursive: true });
  for (const f of DEMO) copy(path.join(ROOT, f), path.join(DIST, f));
}

function layoutPackFiles(): string[] {
  return fs.readdirSync(path.join(ROOT, 'stations3d/layouts')).filter((f) => /^\d{5}\.json$/.test(f)).sort().map((f) => `stations3d/layouts/${f}`);
}

function stationLayoutFiles(): Map<string, string> {
  const out = new Map<string, string>();
  for (const f of layoutPackFiles()) {
    const pack = JSON.parse(fs.readFileSync(path.join(ROOT, f), 'utf8')) as { stations: Record<string, unknown> };
    for (const uic of Object.keys(pack.stations)) out.set(uic + '.json', stationLayoutFile(pack, uic));
  }
  return out;
}

export function stationLayoutFile(pack: { stations: Record<string, unknown> }, uic: string): string {
  return JSON.stringify({ ...pack, stations: { [uic]: pack.stations[uic] } });
}

export function platformsBin(): Buffer {
  return execFileSync(process.execPath, [fileURLToPath(import.meta.url), '--pack-platforms'], { maxBuffer: 1 << 26 });
}

export function stationBuildingsBin(): Buffer {
  const file = JSON.parse(fs.readFileSync(path.join(ROOT, 'data/station-buildings.json'), 'utf8'));
  const ids = Object.values(file.stations as Record<string, string[]>).flat();
  const keys = [...new Set(ids.map((id) => buildingKey(id)).filter((k) => k > 0))].sort((a, b) => a - b);
  return Buffer.from(new Float64Array(keys).buffer);
}

const namedMade = new Map<string, { sources: string; made: Made }>();
const dirsMade = new Map<string, { sources: string; dir: string; made: Made[] }>();
function namedData(): { made: Made[]; define: Record<string, string> } {
  const made: Made[] = [];
  const define: Record<string, string> = {};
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

export function buildScripts(release = false): void {
  writeScripts(makeScripts(release));
}

function makeScripts(release: boolean): Made[] {
  const built: Built = new Map();
  const wk = Object.fromEntries(Object.entries(WORKERS).map(([k, src]) => [k, scriptFile(release, src)])) as Record<keyof typeof WORKERS, { file: string; made: Made[] }>;
  const sw = scriptFile(release, SERVICE_WORKER, 'sw');
  const data = namedData();
  const addons = new Set<string>();
  const dirs: Record<string, string> = {};
  const libs: Made[] = [];
  const library = (l: (typeof LIBRARIES)[number]) => {
    const { dir, made } = libraryFiles(l.name, l.files(addons));
    dirs[l.name] = dir;
    libs.push(...made);
  };
  for (const l of LIBRARIES) if (l.name !== 'three') library(l);
  const define = { ...data.define, ...Object.fromEntries(LIBRARIES.filter((l) => l.define).map((l) => [l.define!, JSON.stringify(dirs[l.name] + '/')])) };
  const scripts = bundle(release, built, { lines: wk.lines.file, buildings: wk.buildings.file, platforms: wk.platforms.file, ppocr: wk.ppocr.file }, define, dirs.maplibre, addons);
  library(LIBRARIES.find((l) => l.name === 'three')!);
  const pages = [...fs.readdirSync(ROOT).filter((f) => f.endsWith('.html') && !(release && notReleased(f))), DEMO_PAGE];
  const made = [
    ...scripts, ...libs, ...data.made,
    ...Object.values(wk).flatMap((w) => w.made), ...classicScripts(release, built, data.define), ...sw.made,
    ...pages.map((p) => buildPage(release, p, built, { ...data.define, __PLATFORMS_WORKER__: JSON.stringify(wk.platforms.file) }, dirs)),
  ];
  checkNoCdn(made);
  return made;
}

const CDNS = ['//unpkg.com/', '//cdn.jsdelivr.net/', '//huggingface.co/'];
function checkNoCdn(made: Made[]): void {
  for (const { file, content } of made) {
    if (LIBRARY_DIR.test(file) || !/\.(js|html)$/.test(file)) continue;
    const text = typeof content === 'string' ? content : Buffer.from(content).toString('utf8');
    const cdn = CDNS.find((c) => text.includes(c));
    if (cdn) throw new Error(`${file} names ${cdn.slice(2, -1)}: the site publishes what the pages load (LIBRARIES; models: scripts/models.mts).`);
  }
}

function copyModels(): void {
  execFileSync(process.execPath, [path.join(ROOT, 'scripts/models.mts')], { stdio: ['ignore', 'inherit', 'inherit'] });
  for (const m of models()) {
    const to = path.join(DIST, hfFile(m));
    fs.mkdirSync(path.dirname(to), { recursive: true });
    copy(cachedModel(m), to);
  }
}

function writeScripts(made: Made[]): void {
  for (const { file, content } of made) {
    const out = path.join(DIST, file);
    if (written.has(file) && LIBRARY_DIR.test(file)) continue;
    fs.mkdirSync(path.dirname(out), { recursive: true });
    fs.writeFileSync(out, content);
  }
  const now = new Set(made.map((m) => m.file));
  for (const file of written) {
    if (now.has(file)) continue;
    fs.rmSync(path.join(DIST, file), { force: true });
    const top = /^([^/]*-[0-9a-f]{10})\//.exec(file)?.[1] ?? /^(.*-[0-9a-f]{10})\/[^/]+$/.exec(file)?.[1];
    if (!top) continue;
    for (let dir = path.dirname(path.join(DIST, file)); dir.startsWith(path.join(DIST, top)); dir = path.dirname(dir)) {
      try { fs.rmdirSync(dir); } catch { break; }
    }
  }
  written = now;
}

export function build({ release = false, clean = release }: { release?: boolean; clean?: boolean } = {}): void {
  const made = makeScripts(release);
  if (clean) {
    fs.rmSync(DIST, { recursive: true, force: true });
    written = new Set();
  }
  fs.mkdirSync(DIST, { recursive: true });
  copyStatic(release);
  copyModels();
  writeScripts(made);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.includes('--pack-platforms')) {
    const { packPlatforms } = await import('../src/platform-pack.ts');
    const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
    vm.runInNewContext(fs.readFileSync(path.join(ROOT, 'platforms.js'), 'utf8'), sandbox);
    process.stdout.write(zlib.gzipSync(packPlatforms(sandbox.window.PLATFORM_DATA!), { level: 9 }));
  } else if (process.argv.includes('--icons')) {
    const dir = path.join(ROOT, 'icons');
    const svg = fs.readFileSync(path.join(dir, 'icon.svg'), 'utf8');
    const square = svg.replace(' rx="112"', '');
    const maskable = square.replace('<g id="glyph">', '<g id="glyph" transform="translate(256 256) scale(.8) translate(-256 -256)">');
    const render = (src: string, size: number, out: string) => execFileSync('rsvg-convert', ['-w', String(size), '-h', String(size), '-o', path.join(dir, out)], { input: src });
    render(svg, 192, 'icon-192.png');
    render(svg, 512, 'icon-512.png');
    render(square, 180, 'apple-touch-icon.png');
    render(maskable, 512, 'maskable-512.png');
    console.log('wrote icons/*.png');
  } else {
    const release = process.argv.includes('--release');
    const started = Date.now();
    try {
      build({ release, clean: true });
      console.log(`dist/ built in ${Date.now() - started} ms${release ? ' (release)' : ''}`);
    } catch (e) {
      console.error(e instanceof Error ? e.message : e);
      process.exit(1);
    }
  }
}
