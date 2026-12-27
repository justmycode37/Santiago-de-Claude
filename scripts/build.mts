// Builds the site into dist/: node scripts/build.mts [--release [--no-config] | --pack-platforms | --icons]
// (--no-config: the pages name no config.js, as none is published; without it one can be put into dist/ after the build)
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
import { stillHtml, stillWords } from '../src/shell/still.ts';
import { LOOK_FILES, LOOK_STYLES, STATION_INDEX } from '../src/sw/names.ts';
export const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
export const DIST = path.join(ROOT, 'dist');
export const SRC = path.join(ROOT, 'src');
export const STATIC_DIRS = [
  'icons', 'event-images', 'stop-images', 'stations3d', 'models',
  'map-places', 'bridges', 'ski', 'mtb', 'profile-website', 'preview', 'explore', 'vehicles3d', 'landmarks3d',
];
const ENTRIES = ['src/main.ts', 'src/pages/scan-bench.ts', 'src/pages/station3d-solid.page.ts'];
const SCRIPTS = ['src/translate.ts'], SERVICE_WORKER = 'src/sw/sw.ts';
const WORKERS = {
  lines: 'src/app/lines-worker.ts', buildings: 'src/app/buildings-worker.ts',
  platforms: 'src/app/platforms-worker.ts', models: 'src/app/models-worker.ts', ppocr: 'src/ppocr-worker.ts', yolox: 'src/yolox-worker.ts',
} as const;
const at = (rel: string) => path.join(ROOT, rel), outPath = (rel: string) => path.join(DIST, rel);
const readText = (rel: string) => fs.readFileSync(at(rel), 'utf8'), readBin = (rel: string) => fs.readFileSync(at(rel));
const asText = (c: string | Uint8Array) => (typeof c === 'string' ? c : Buffer.from(c).toString('utf8'));
const ensureDir = (p: string) => fs.mkdirSync(p, { recursive: true });
const pkgVer = (p: string) => (JSON.parse(readText(`node_modules/${p}/package.json`)) as { version: string }).version;
const MAPLIBRE_VERSION = pkgVer('maplibre-gl'), THREE_VERSION = pkgVer('three');
const MAPLIBRE_CDN = `https://unpkg.com/maplibre-gl@${MAPLIBRE_VERSION}/dist/`, MAPLIBRE_URL = `${MAPLIBRE_CDN}maplibre-gl.mjs`;
const EXTERNAL = ['three', 'three/addons/*', MAPLIBRE_URL], ALIAS = { 'maplibre-gl': MAPLIBRE_URL };
type LibraryFile = [published: string, source: string];
const libFiles = (dir: string, list: string): LibraryFile[] => list.split(' ').map((f) => [f, `${dir}/${f}`]);
const LIBRARIES: { name: string; define?: string; files: (addons: Set<string>) => LibraryFile[] }[] = [
  { name: 'maplibre', files: () => libFiles('maplibre-gl/dist',
    'maplibre-gl.mjs maplibre-gl.mjs.map maplibre-gl-worker.mjs maplibre-gl-worker.mjs.map maplibre-gl.css') },
  { name: 'three', files: (addons) => [['three.module.min.js', 'three/build/three.module.min.js'],
    ...threeAddons(addons).map((f): LibraryFile => [`addons/${f}`, `three/examples/jsm/${f}`])] },
  { name: 'ort', define: '__ORT_DIST__', files: () => libFiles('onnxruntime-web/dist',
    'ort.wasm.min.js ort.wasm.min.js.map ort-wasm-simd-threaded.mjs ort-wasm-simd-threaded.wasm') },
];
const LIBRARY_DIR = new RegExp(`(^|/)(?:${LIBRARIES.map((l) => l.name).join('|')})-[0-9a-f]{10}/`);
const MARKER = /^([ \t]*)<!-- build: (src\/[\w./-]+)((?: [a-z]+="[^"]*")*) -->[ \t]*$/gm;
const DEMO = ['demo/opening.jpg', 'demo/santiago.mp4', 'demo/play-1e5ef0e1b62a.mp4'];
const notReleased = (file: string) => /-dev\.html$/.test(file) || file === 'config.example.js' || file === 'config.js';
// (the last: the address the pages name it by, which buildPage() replaces by its name by content)
const NAMED_DATA: [string, string, string[], ((release: boolean) => Buffer)?, string?][] = [
  // The new look's stylesheets, in the order in which their rules count (src/inline/look-css.ts)
  ...([['look-shell.css', '__LOOK_SHELL__', ['shell.css']], ['look-pages.css', '__LOOK_PAGES__', ['search13.css', 'map13.css', 'now.css', 'explore.css', 'trip.css']], ['app-rest.css', '__APP_REST__', ['app-rest.css', 'travel.css']]] as const)
    .map(([name, def, from]): [string, string, string[], (release: boolean) => Buffer] => [name, def, [...from], (release) => ((css) => Buffer.from(release ? minifyCss(css) : css))(from.map(readText).join('\n'))]),
  ['platforms.bin', '__PLATFORMS__', ['platforms.js', 'src/platform-pack.ts'], platformsBin],
  ['shelter.js', '__SHELTER__', ['shelter.js']],
  ['draco-decoder.js', '__DRACO_JS__', ['node_modules/draco3d/draco_decoder_nodejs.js']],
  ['draco-decoder.wasm', '__DRACO_WASM__', ['node_modules/draco3d/draco_decoder.wasm']],
  ['station-buildings.bin', '__STATION_BUILDINGS__', ['data/station-buildings.json'], stationBuildingsBin],
  ['station-index.js', '__STATION_INDEX__', ['stations3d/index.js'], undefined, 'stations3d/index.js'],
  ['station-layout-index.js', '__STATION_LAYOUT_INDEX__', ['stations3d/layouts/index.js'], undefined, 'stations3d/layouts/index.js'],
];
/** The new look's parts that a start without a connection needs as well (docs/look-13.md): the service worker keeps them with the page's own files. */
// (asked for by src/inline/look.ts as the page is read)
const LOOK_FIRST = ['src/shell/frame.ts', 'src/app/map13.ts', 'src/engine-rpc.ts'];
const LOOK_PARTS = [
  'src/shell/frame.ts', 'src/explore/index.ts', 'src/shell/trip.ts', 'src/shell/search-page.ts', 'src/shell/search-trip.ts',
  'src/app/map13.ts', 'src/app/xray.ts', 'src/app/model-layer.ts', 'src/app/map13-trees.ts',
];
const fromNamed = (file: string) => NAMED_DATA.some(([, , from]) => from.includes(file));
const dirFiles = (rel: string, re: RegExp) =>
  (fs.existsSync(at(rel)) ? fs.readdirSync(at(rel)).filter((f) => re.test(f)).sort().map((f) => `${rel}/${f}`) : []);
const NAMED_DIRS: [string, string, () => string[], (files: string[]) => Map<string, string>][] = [
  ['stations3d/layouts', '__STATION_LAYOUTS__', () => dirFiles('stations3d/layouts', /^\d{5}\.json$/), (files) => new Map(files.flatMap((f) => {
    const pack = JSON.parse(readText(f)) as { stations: Record<string, unknown> };
    return Object.keys(pack.stations).map((uic): [string, string] => [uic + '.json', stationLayoutFile(pack, uic)]);
  }))],
  ['i18n', '__I18N__', () => dirFiles('src/i18n', /^[a-z]{2}\.json$/),
    (files) => new Map(files.map((f) => [path.basename(f), JSON.stringify(JSON.parse(readText(f)))]))],
];
const output = (release: boolean) => ({ target: 'esnext', charset: 'utf8', logLevel: 'silent', minify: release } as const);
const served = (file: string) => path.relative(DIST, file).split(path.sep).join('/');
const outputs = (files: esbuild.OutputFile[]): Made[] => files.map((f) => ({ file: served(f.path), content: f.contents }));
const maplibreStandIn = (dir: string) => `${MAPLIBRE_URL}#${dir}`;
const mtimes = (files: string[]) => files.map((f) => fs.statSync(at(f)).mtimeMs).join();
function esbuildTry<T>(fn: () => T): T {
  try {
    return fn();
  } catch (e) {
    const errors = (e as esbuild.BuildFailure).errors;
    if (!errors) throw e instanceof Error ? e : new Error(String(e));
    const fmt = (m: esbuild.Message) => (m.location ? `${m.location.file}:${m.location.line}:${m.location.column}: ` : '') + m.text;
    throw new Error(errors.map(fmt).join('\n'), { cause: e });
  }
}
const buildSync = <T extends esbuild.BuildOptions>(opts: esbuild.SameShape<esbuild.BuildOptions, T>) => esbuildTry(() => esbuild.buildSync(opts));
const minifyCss = (css: string) => esbuildTry(() => esbuild.transformSync(css, { ...output(true), loader: 'css' }).code.trimEnd());
type Made = { file: string; content: string | Uint8Array };
type Built = Map<string, { file: string; imports: string[]; graph?: Record<string, string[]> }>;
type BuiltScript = { file: string; made: Made[] };
let written = new Set<string>();
export function bundle(
  release: boolean, built: Built, workers: Record<keyof typeof WORKERS, string>,
  data: Record<string, string>, maplibreDir: string, addons: Set<string>,
): Made[] {
  const standIn = maplibreStandIn(maplibreDir);
  const workerDefs = Object.fromEntries(Object.entries(workers).map(([k, v]) => [`__${k.toUpperCase()}_WORKER__`, JSON.stringify(v)]));
  const result = buildSync({
    ...output(release), absWorkingDir: ROOT, entryPoints: ENTRIES, bundle: true, splitting: true, format: 'esm',
    outdir: DIST, outbase: SRC, entryNames: '[dir]/[name]-[hash]', chunkNames: 'chunks/[name]-[hash]', sourcemap: true,
    external: [...EXTERNAL, standIn], alias: { ...ALIAS, 'maplibre-gl': standIn }, metafile: true, write: false,
    define: { __CHECK_STYLES__: JSON.stringify(!release), ...workerDefs, ...data },
  });
  const meta = result.metafile.outputs, name = (f: string) => served(at(f));
  for (const out of Object.values(meta))
    for (const i of out.imports) if (i.external && i.path.startsWith('three/addons/')) addons.add(i.path.slice('three/addons/'.length));
  const statics = (f: string) => meta[f].imports.filter((i) => i.kind === 'import-statement' && !i.external).map((i) => i.path);
  for (const [file, out] of Object.entries(meta)) {
    if (!out.entryPoint) continue;
    const imports: string[] = [], seen = new Set<string>(), graph: Record<string, string[]> = {};
    const walk = (f: string) => {
      for (const i of statics(f)) if (!seen.has(i)) {
        seen.add(i);
        imports.push(name(i));
        walk(i);
      }
    };
    const reach = (f: string) => {
      if (graph[name(f)]) return;
      graph[name(f)] = statics(f).map(name);
      for (const i of meta[f].imports) if (!i.external && (i.kind === 'import-statement' || i.kind === 'dynamic-import')) reach(i.path);
    };
    walk(file);
    reach(file);
    built.set(out.entryPoint, { file: name(file), imports, graph });
    if (ENTRIES.includes(out.entryPoint)) {
      const inputs = [file, ...seen].flatMap((f) => Object.keys(meta[f].inputs));
      checkInputs(out.entryPoint, inputs, /^src\/extensions\/[^/]+\/(?!manifest\.ts$)/,
        'imports add-on code as it starts (only an add-on\'s manifest.ts may be)');
      if (out.entryPoint === 'src/main.ts') {
        if (!/setAttribute\(\s*["'`]data-started["'`]/.test(result.outputFiles.find((f) => f.path === at(file))!.text))
          throw new Error('src/main.ts does not set data-started on <html>: src/inline/start-guard.ts would say the page could not start');
        checkInputs(out.entryPoint, inputs, /^(src\/gen\/kante\/v1\/engine_pb\.js|node_modules\/@(bufbuild\/protobuf|connectrpc\/connect(-web)?)\/)/,
          'imports the engine\'s client as it starts (src/engine-rpc.ts loads it later)');
        checkInputs(out.entryPoint, inputs, /^src\/station-route\.ts$/, 'imports the station router as it starts (src/station3d.ts loads it later)');
      }
    }
  }
  checkLoads(result.outputFiles, new Set(Object.keys(meta).map(name)), release);
  return outputs(result.outputFiles).map((m) => (m.file.endsWith('.js') ? { file: m.file, content: localMapLibre(m.file, m.content, maplibreDir) } : m));
}
function checkInputs(entry: string, inputs: string[], re: RegExp, msg: string): void {
  const bad = [...new Set(inputs.filter((f) => re.test(f)))];
  if (bad.length) throw new Error(`${entry} ${msg}: ${bad.join(', ')}`);
}
function localMapLibre(file: string, content: string | Uint8Array, dir: string): string | Uint8Array {
  const text = asText(content), standIn = maplibreStandIn(dir);
  if (!text.includes(standIn)) return content;
  let local = path.posix.relative(path.posix.dirname(file), `${dir}/maplibre-gl.mjs`);
  if (!local.startsWith('.')) local = './' + local;
  if (local.length > standIn.length) throw new Error(`${file}: MapLibre's address ${local} is longer than ${standIn}`);
  return Buffer.from(text.split(`"${standIn}"`).join(`"${local}"${' '.repeat(standIn.length - local.length)}`), 'utf8');
}
const hashCache = new Map<string, { sources: string; key: string; made: Made[] }>();
function cachedHashed(id: string, sources: string, make: () => { key: string; made: Made[] }): { key: string; made: Made[] } {
  const last = hashCache.get(id);
  if (last?.sources === sources) return last;
  const built = { sources, ...make() };
  hashCache.set(id, built);
  return built;
}
const sha10 = (v: string | Uint8Array) => crypto.createHash('sha256').update(v).digest('hex').slice(0, 10);
const hashEntries = (entries: readonly (readonly [string, string | Uint8Array])[]) => {
  const h = crypto.createHash('sha256');
  for (const [k, v] of entries) h.update(k + '\0').update(v).update('\0');
  return h.digest('hex').slice(0, 10);
};
const hashedDir = (id: string, prefix: string, sources: string, make: () => readonly (readonly [string, string | Uint8Array])[]) =>
  cachedHashed(id, sources, () => {
    const entries = make(), dir = `${prefix}-${hashEntries(entries)}`;
    return { key: dir, made: entries.map(([name, content]): Made => ({ file: `${dir}/${name}`, content })) };
  });
function threeAddons(wanted: Set<string>): string[] {
  const all = new Set<string>(), todo = [...wanted];
  while (todo.length) {
    const f = todo.pop()!;
    if (all.has(f)) continue;
    all.add(f);
    for (const [, spec] of readText(`node_modules/three/examples/jsm/${f}`).matchAll(/\b(?:from|import)\s*\(?\s*['"]([^'"]+)['"]/g)) {
      if (spec.startsWith('.')) todo.push(path.posix.normalize(path.posix.join(path.posix.dirname(f), spec)));
      else if (spec.startsWith('three/addons/')) todo.push(spec.slice('three/addons/'.length));
      else if (spec !== 'three') throw new Error(`three/addons/${f} imports ${spec}, which the pages' import map does not have`);
    }
  }
  return [...all].sort();
}
function checkLoads(files: esbuild.OutputFile[], made: Set<string>, release: boolean): void {
  const call = release ? /[\w$]\(import\.meta\.url,\(\)=>$/ : /\bload\d*\(import\.meta\.url, \(\) => $/;
  for (const f of files) if (f.path.endsWith('.js')) {
    for (const m of f.text.matchAll(/\bimport\(\s*(["'])([^"']+)\1\s*\)/g)) {
      const target = served(path.resolve(path.dirname(f.path), m[2])), before = f.text.slice(Math.max(0, m.index! - 60), m.index);
      if (made.has(target) && (!call.test(before) || f.text[m.index! + m[0].length] !== ')'))
        throw new Error(`${served(f.path)}: import("${m[2]}") is not loaded through load(import.meta.url, () => import(…)) (src/lazy.ts)`);
    }
  }
}
const START_GUARD = 'src/inline/start-guard.ts';
const classicScript = (release: boolean, source: string, name?: string, define: Record<string, string> = {}) => buildSync({
  ...output(release), absWorkingDir: ROOT, entryPoints: [source], bundle: true, format: 'iife',
  // (what tells an old browser that it is too old has to be read by it)
  ...(source === START_GUARD && { target: 'es2015' }),
  external: EXTERNAL, alias: ALIAS, write: false, define, tsconfigRaw: { compilerOptions: { alwaysStrict: false } },
  ...(name ? { outdir: DIST, entryNames: name, sourcemap: true, metafile: true } : {}),
});
function scriptFile(release: boolean, source: string, name = '[name]-[hash]', define: Record<string, string> = {}): BuiltScript {
  const result = classicScript(release, source, name, define);
  const [file] = Object.keys(result.metafile!.outputs).filter((f) => f.endsWith('.js'));
  return { file: served(at(file)), made: outputs(result.outputFiles!) };
}
export function inlineScript(release: boolean, source: string, define: Record<string, string>): string {
  const code = classicScript(release, source, undefined, define).outputFiles![0].text, end = code.search(/<\/script/i);
  if (end >= 0) throw new Error(`${source}: "</script" (line ${code.slice(0, end).split('\n').length} of the script) `
    + 'would end the <script> in the page. Write it as \'<\\/script\'.');
  return code.endsWith('\n') ? code : code + '\n';
}
function buildPage(
  release: boolean, config: boolean, page: string, built: Built, define: Record<string, string>, dirs: Record<string, string>,
): Made {
  let html = readText(page);
  for (const [, v, worker, w] of html.matchAll(/maplibre-gl@([\w.-]+)\/dist\/maplibre-gl(?:\.css|\.mjs|(-worker\.mjs)(?:\?v=([\w.-]+))?)/g)) {
    if (v !== MAPLIBRE_VERSION) throw new Error(`${page}: maplibre-gl@${v}, but ${MAPLIBRE_VERSION} is installed (package.json)`);
    if (worker && w !== MAPLIBRE_VERSION)
      throw new Error(`${page}: MapLibre's worker as ?v=${w ?? '(none)'}, but MapLibre asks for it as ?v=${MAPLIBRE_VERSION}`);
  }
  const up = '../'.repeat(page.split('/').length - 1), three = `https://unpkg.com/three@${THREE_VERSION}/`;
  for (const [, v] of html.matchAll(/unpkg\.com\/three@([\w.-]+)\//g))
    if (v !== THREE_VERSION) throw new Error(`${page}: three@${v}, but ${THREE_VERSION} is installed (package.json)`);
  html = html.split(MAPLIBRE_CDN).join(`${up}${dirs.maplibre}/`)
    .split(`${three}build/three.module.min.js`).join(`${up || './'}${dirs.three}/three.module.min.js`)
    .split(`${three}examples/jsm/`).join(`${up || './'}${dirs.three}/addons/`);
  if (page === 'index.html') {
    const restCss = JSON.parse(define.__APP_REST__) as string;
    html = html.replace('<link rel="stylesheet" href="travel.css" />',
      () => `<link id="appRestCss" rel="stylesheet" href="${up}${restCss}" media="print" onload="this.media='all'" /><noscript><link rel="stylesheet" href="${up}${restCss}" /></noscript>`);
  }
  for (const [, def, , , named] of NAMED_DATA) if (named) {
    const file = JSON.parse(define[def]) as string;
    if (!STATION_INDEX.test(file)) throw new Error(`${named} is published as ${file}, which src/sw/names.ts STATION_INDEX does not match`);
    html = html.split(`src="${named}"`).join(`src="${up}${file}"`);
  }
  if (release) {
    html = html.replace(/^[ \t]*<script\b[^>]*\ssrc="([\w.-]+)"[^>]*><\/script>[ \t]*\r?\n/gm,
      (tag, file: string) => (notReleased(file) && !(config && file === 'config.js') ? '' : tag))
      .replace(/(<style>)([\s\S]*?)(<\/style>)/g, (_, o: string, css: string, c: string) => o + minifyCss(css) + c)
      .replace(/^[ \t]*<!--(?! build: )(?:(?!-->)[\s\S])*-->[ \t]*\r?\n/gm, '');
    const bi = html.indexOf('<body');
    if (bi >= 0) html = html.slice(0, bi) + html.slice(bi).replace(/(?<!--)>\r?\n[ \t]+<(?!!-- build: )/g, '><');
  }
  const scripts = [...html.matchAll(MARKER)].map((m) => m[2]), early = scripts.indexOf('src/inline/early.ts');
  if (early >= 0 && !scripts.slice(0, early).includes(START_GUARD))
    throw new Error(`${page}: ${START_GUARD} must run before src/inline/early.ts`);
  const made = html.replace(MARKER, (_line, indent: string, source: string, attributes: string) => {
    const b = built.get(source);
    if (ENTRIES.includes(source)) {
      const entries = Object.entries(b!.graph || {});
      const files = [...new Set(entries.flatMap(([f, is]) => [f, ...is]))];
      const idx = new Map(files.map((f, i) => [f, i]));
      const compact = { f: files.map((f) => up + f), e: entries.map(([f, is]) => [idx.get(f)!, ...is.map((x) => idx.get(x)!)]) };
      return [`${indent}<script type="application/json" id="bundle-files">${JSON.stringify(compact)}</script>`,
        ...(source === 'src/main.ts' ? [
          `${indent}<script type="application/json" id="boot-files">${JSON.stringify(partFiles(built, ['src/app-boot.ts', 'src/extensions/addons-page.ts', 'src/onboarding.ts', 'src/walk-pace-impl.ts']))}</script>`,
          `${indent}<script type="application/json" id="look-files">${JSON.stringify(lookFiles(built, define))}</script>`,
        ] : []),
        ...(source === 'src/main.ts' ? [] : b!.imports.map((f) => `${indent}<link rel="modulepreload" href="${up}${f}" />`)),
        `${indent}<script${attributes} src="${up}${b!.file}"></script>`].join('\n');
    }
    if (SCRIPTS.includes(source)) return `${indent}<script${attributes} src="${up}${b!.file}"></script>`;
    const mainBuilt = built.get('src/main.ts');
    const own = source === 'src/inline/look.ts'
      ? { ...define, __LOOK_FIRST__: JSON.stringify(partFiles(built, LOOK_FIRST)), __APP_BOOT__: JSON.stringify(partFiles(built, ['src/app-boot.ts'])), __MAPLIBRE_JS__: JSON.stringify(`${up}${dirs.maplibre}/maplibre-gl.mjs`), __MAPLIBRE_WORKER__: JSON.stringify(`${up}${dirs.maplibre}/maplibre-gl-worker.mjs?v=${MAPLIBRE_VERSION}`) }
      : source === 'src/inline/still.ts' ? { ...define, ...stillParts() }
      : source === 'src/inline/translate-stub.ts' ? { ...define, __TRANSLATE__: JSON.stringify(`${up}${built.get('src/translate.ts')!.file}`) }
      : define;
    const headPreloads = source === 'src/inline/look.ts' && page === 'index.html' && mainBuilt
      ? '\n' + [mainBuilt.file, ...mainBuilt.imports].map((f) => `${indent}<link rel="modulepreload" href="${up}${f}" />`).join('\n')
      : '';
    return `${indent}<script${attributes}>\n${inlineScript(release, source, own)}${indent}</script>${headPreloads}`;
  });
  if (page === 'index.html') {
    checkOfflineMarks(page, made);
    if (!LOOK_FILES.test(made)) throw new Error(`${page}: the service worker does not find the list look-files (src/sw/names.ts)`);
  }
  return { file: page, content: made };
}
/** The new look's first picture and its words (src/inline/still.ts). */
const stillParts = () => ({ __LOOK_STILL__: JSON.stringify(stillHtml()),
  __LOOK_STILL_WORDS__: JSON.stringify({ en: stillWords({}), ...Object.fromEntries(['de', 'fr', 'it'].map((l) => [l, stillWords(JSON.parse(readText(`src/i18n/${l}.json`)))])) }) });
/** The files of these parts that the page itself does not name. */
function partFiles(built: Built, parts: string[]): string[] {
  const own = new Set(built.get('src/main.ts')!.imports);
  return [...new Set(parts.flatMap((p) => { const b = built.get(p); if (!b) throw new Error(`${p} is not a part of its own: LOOK_PARTS`); return [b.file, ...b.imports]; }))].filter((f) => !own.has(f));
}
function lookFiles(built: Built, define: Record<string, string>): string[] {
  const styles = ['__LOOK_SHELL__', '__LOOK_PAGES__'].map((d) => JSON.parse(define[d]) as string);
  const bad = styles.find((f) => !LOOK_STYLES.test(f));
  if (bad) throw new Error(`${bad}: src/sw/names.ts LOOK_STYLES does not match it`);
  return [...styles, built.get('src/translate.ts')!.file, ...partFiles(built, LOOK_PARTS)];
}
function checkOfflineMarks(page: string, html: string): void {
  for (const [tag] of html.matchAll(/<(?:script|link)\b[^>]*>/gi)) {
    const script = /^<script/i.test(tag), ref = /\s(?:src|href)=["']?([^"'\s>]+)/i.exec(tag)?.[1];
    if ((!script && !/\srel=["']?stylesheet/i.test(tag)) || !ref || /^(?:[a-z]+:|\/\/)/i.test(ref) || /-[A-Z2-7]{8}\.js$/.test(ref)
      || STATION_INDEX.test(ref) || LIBRARY_DIR.test(ref))
      continue;
    const marked = script ? /^<script\b[^>]*\ssrc="[^"?#]+"/.test(tag) : /^<link\b[^>]*\srel="stylesheet"[^>]*\shref="[^"?#]+"/.test(tag);
    if (!marked) throw new Error(`${page}: ${tag} would not be marked in the service worker's offline copy (src/sw/sw.ts markCopy()): `
      + 'write it as <script src="…"> or <link rel="stylesheet" href="…">, in double quotes, without a query');
  }
}
// What stands around a station is drawn from its .solid.js: the pages read neither `shell` nor `shellMesh` of the model beside it.
const STATION_MODEL = /[\\/]stations3d[\\/][\w-]+\.js$/;
export const stationModelFile = (text: string) =>
  text.replace(/,"shell":\[.*?\](?=,"tracks":\[)/, '').replace(/,"shellMesh":\[.*\](?=\};?\s*$)/, '');
function copy(from: string, to: string): void {
  const a = fs.statSync(from), b = fs.statSync(to, { throwIfNoEntry: false });
  if (STATION_MODEL.test(from)) {
    // (ctime: the sizes always differ here, and a file put back from elsewhere may bring an older mtime)
    if (!b || b.mtimeMs < a.ctimeMs) fs.writeFileSync(to, stationModelFile(fs.readFileSync(from, 'utf8')));
    return;
  }
  if (!b || b.size !== a.size || b.mtimeMs < a.mtimeMs) fs.copyFileSync(from, to, fs.constants.COPYFILE_FICLONE);
}
function copyDir(from: string, to: string): void {
  ensureDir(to);
  for (const e of fs.readdirSync(from, { withFileTypes: true })) (e.isDirectory() ? copyDir : copy)(path.join(from, e.name), path.join(to, e.name));
}
export function copyStatic(release: boolean): void {
  for (const f of fs.readdirSync(ROOT).filter((f) => /\.(css|js|webmanifest)$/.test(f) && !(release && notReleased(f)) && !fromNamed(f)))
    if (release && f.endsWith('.css')) fs.writeFileSync(outPath(f), minifyCss(readText(f)) + '\n');
    else copy(at(f), outPath(f));
  for (const d of STATIC_DIRS) copyDir(at(d), outPath(d));
  ensureDir(outPath('demo'));
  for (const f of DEMO) copy(at(f), outPath(f));
}
export const stationLayoutFile = (pack: { stations: Record<string, unknown> }, uic: string) =>
  JSON.stringify({ ...pack, stations: { [uic]: pack.stations[uic] } });
export function platformsBin(): Buffer {
  return execFileSync(process.execPath, [fileURLToPath(import.meta.url), '--pack-platforms'], { maxBuffer: 1 << 26 });
}
export function stationBuildingsBin(): Buffer {
  const ids = Object.values(JSON.parse(readText('data/station-buildings.json')).stations as Record<string, string[]>).flat();
  const keys = [...new Set(ids.map((id) => buildingKey(id)).filter((k) => k > 0))].sort((a, b) => a - b);
  return Buffer.from(new Float64Array(keys).buffer);
}
function namedData(release: boolean): { made: Made[]; define: Record<string, string> } {
  const made: Made[] = [], define: Record<string, string> = {};
  const add = (def: string, res: { key: string; made: Made[] }) => {
    made.push(...res.made);
    define[def] = JSON.stringify(res.key);
  };
  for (const [name, def, from, make] of NAMED_DATA) add(def, cachedHashed(`file:${name}`, mtimes(from), () => {
    const content = make ? make(release) : readBin(from[0]), file = name.replace(/(\.[a-z]+)$/, `-${sha10(content)}$1`);
    return { key: file, made: [{ file, content }] };
  }));
  for (const [dir, def, from, make] of NAMED_DIRS) {
    const files = from();
    add(def, hashedDir(`dir:${dir}`, dir, mtimes(files), () => [...make(files)].sort(([a], [b]) => (a < b ? -1 : 1))));
  }
  return { made, define };
}
export const buildScripts = (release = false): void => writeScripts(makeScripts(release));
export function makeScripts(release: boolean, config = true): Made[] {
  const built: Built = new Map(), addons = new Set<string>(), dirs: Record<string, string> = {}, libs: Made[] = [];
  const wk = Object.fromEntries(Object.entries(WORKERS).map(([k, s]) => [k, scriptFile(release, s)])) as Record<keyof typeof WORKERS, BuiltScript>;
  const wkFiles = Object.fromEntries(Object.entries(wk).map(([k, w]) => [k, w.file])) as Record<keyof typeof WORKERS, string>;
  const sw = scriptFile(release, SERVICE_WORKER, 'sw'), data = namedData(release);
  const library = (l: (typeof LIBRARIES)[number]) => {
    const files = l.files(addons);
    const sources = files.map(([f, from]) => `${f}:${fs.statSync(at(`node_modules/${from}`)).mtimeMs}`).join();
    const { key, made } = hashedDir(`lib:${l.name}`, l.name, sources, () => files.map(([f, from]) => [f, readBin(`node_modules/${from}`)] as const));
    dirs[l.name] = key;
    libs.push(...made);
  };
  for (const l of LIBRARIES) if (l.name !== 'three') library(l);
  const define = { ...data.define, ...Object.fromEntries(LIBRARIES.filter((l) => l.define).map((l) => [l.define!, JSON.stringify(dirs[l.name] + '/')])) };
  const scripts = bundle(release, built, wkFiles, define, dirs.maplibre, addons);
  library(LIBRARIES.find((l) => l.name === 'three')!);
  const classic = SCRIPTS.flatMap((source) => {
    const { file, made } = scriptFile(release, source, undefined, data.define);
    built.set(source, { file, imports: [] });
    return made;
  });
  const pages = [...fs.readdirSync(ROOT).filter((f) => f.endsWith('.html') && !(release && notReleased(f))), 'demo/index.html'];
  const made = [
    ...scripts, ...libs, ...data.made, ...Object.values(wk).flatMap((w) => w.made), ...classic, ...sw.made,
    ...pages.map((p) => buildPage(release, config, p, built, { ...data.define, __PLATFORMS_WORKER__: JSON.stringify(wk.platforms.file) }, dirs)),
  ];
  for (const { file, content } of made) if (!LIBRARY_DIR.test(file) && /\.(js|html)$/.test(file)) {
    const text = asText(content), cdn = ['//unpkg.com/', '//cdn.jsdelivr.net/', '//huggingface.co/'].find((c) => text.includes(c));
    if (cdn) throw new Error(`${file} names ${cdn.slice(2, -1)}: the site publishes what the pages load (LIBRARIES; models: scripts/models.mts).`);
  }
  if (release) checkPublished(made, config);
  return made;
}
export function published(file: string, made: Set<string>): boolean {
  if (made.has(file) || DEMO.includes(file)) return true;
  if (!file.includes('/')) return /\.(css|js|webmanifest)$/.test(file) && !notReleased(file) && !fromNamed(file) && fs.existsSync(at(file));
  return STATIC_DIRS.some((d) => file.startsWith(d + '/')) && !!fs.statSync(at(file), { throwIfNoEntry: false })?.isFile();
}
function checkPublished(made: Made[], config: boolean): void {
  const files = new Set(made.map((m) => m.file));
  for (const { file: page, content } of made) if (page.endsWith('.html')) for (const [tag] of asText(content).matchAll(/<(?:script|link)\b[^>]*>/g)) {
    const ref = /\s(?:src|href)="([^"]+)"/.exec(tag)?.[1];
    if (!ref || /^(?:[a-z]+:|\/\/|#)/i.test(ref)) continue;
    const file = path.posix.join(path.posix.dirname(page), ref.replace(/[?#].*$/, ''));
    if (!(config && file === 'config.js') && !published(file, files)) throw new Error(`${page}: ${tag} names ${file}, which the release does not publish`);
  }
}
function writeScripts(made: Made[]): void {
  for (const { file, content } of made) if (!written.has(file) || !LIBRARY_DIR.test(file)) {
    const out = outPath(file);
    ensureDir(path.dirname(out));
    fs.writeFileSync(out, content);
  }
  const now = new Set(made.map((m) => m.file));
  for (const file of written) if (!now.has(file)) {
    fs.rmSync(outPath(file), { force: true });
    const top = /^([^/]*-[0-9a-f]{10})\//.exec(file)?.[1] ?? /^(.*-[0-9a-f]{10})\/[^/]+$/.exec(file)?.[1];
    if (!top) continue;
    for (let dir = path.dirname(outPath(file)); dir.startsWith(outPath(top)); dir = path.dirname(dir)) {
      try {
        fs.rmdirSync(dir);
      } catch {
        break;
      }
    }
  }
  written = now;
}
export function build({ release = false, clean = release, config = true }: { release?: boolean; clean?: boolean; config?: boolean } = {}): void {
  const made = makeScripts(release, config);
  if (clean) {
    fs.rmSync(DIST, { recursive: true, force: true });
    written = new Set();
  }
  ensureDir(DIST);
  copyStatic(release);
  execFileSync(process.execPath, [at('scripts/models.mts')], { stdio: ['ignore', 'inherit', 'inherit'] });
  for (const m of models()) {
    const to = outPath(hfFile(m));
    ensureDir(path.dirname(to));
    copy(cachedModel(m), to);
  }
  writeScripts(made);
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv.includes('--pack-platforms')) {
    const { packPlatforms } = await import('../src/platform-pack.ts');
    const sandbox = { window: {} as { PLATFORM_DATA?: PlatformData } };
    vm.runInNewContext(readText('platforms.js'), sandbox);
    process.stdout.write(zlib.gzipSync(packPlatforms(sandbox.window.PLATFORM_DATA!), { level: 9 }));
  } else if (process.argv.includes('--icons')) {
    const dir = at('icons'), svg = readText('icons/icon.svg'), square = svg.replace(' rx="112"', '');
    const maskable = square.replace('<g id="glyph">', '<g id="glyph" transform="translate(256 256) scale(.8) translate(-256 -256)">');
    for (const [src, size, out] of [[svg, 192, 'icon-192.png'], [svg, 512, 'icon-512.png'],
      [square, 180, 'apple-touch-icon.png'], [maskable, 512, 'maskable-512.png']] as const)
      execFileSync('rsvg-convert', ['-w', String(size), '-h', String(size), '-o', path.join(dir, out)], { input: src });
    console.log('wrote icons/*.png');
  } else {
    const release = process.argv.includes('--release'), started = Date.now();
    try {
      build({ release, clean: true, config: !process.argv.includes('--no-config') });
      console.log(`dist/ built in ${Date.now() - started} ms${release ? ' (release)' : ''}`);
    } catch (e) {
      console.error(e instanceof Error ? e.message : e);
      process.exit(1);
    }
  }
}
