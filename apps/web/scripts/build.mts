// Lean esbuild bundler for the Santiago web PWA (apps/web/src -> apps/web/dist).
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import esbuild from 'esbuild';

const SCRIPTS_DIR = path.dirname(fileURLToPath(import.meta.url));
export const WEB_DIR = path.dirname(SCRIPTS_DIR);
export const REPO_ROOT = path.dirname(path.dirname(WEB_DIR));
export const DEFAULT_OUT_DIR = path.join(WEB_DIR, 'dist');

export interface BuildOptions {
  release?: boolean;
  noConfig?: boolean;
  outDir?: string;
}

export interface BuildResult {
  outDir: string;
  files: string[];
  tookMs: number;
}

function copyDir(srcDir: string, dstDir: string): void {
  fs.mkdirSync(dstDir, { recursive: true });
  for (const entry of fs.readdirSync(srcDir, { withFileTypes: true })) {
    const src = path.join(srcDir, entry.name);
    const dst = path.join(dstDir, entry.name);
    if (entry.isDirectory()) copyDir(src, dst);
    else fs.copyFileSync(src, dst);
  }
}

function listRelativeFiles(dir: string, prefix = ''): string[] {
  const out: string[] = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
    if (entry.isDirectory()) out.push(...listRelativeFiles(path.join(dir, entry.name), rel));
    else out.push(rel);
  }
  return out.sort();
}

export async function buildWeb(options: BuildOptions = {}): Promise<BuildResult> {
  const started = Date.now();
  const release = Boolean(options.release);
  const outDir = options.outDir ?? DEFAULT_OUT_DIR;
  const stageDir = `${outDir}.stage.${process.pid}`;

  const serverJson = JSON.parse(fs.readFileSync(path.join(REPO_ROOT, 'shared/server.json'), 'utf8')) as {
    engine: string;
  };
  const define = {
    __DEFAULT_ENGINE__: JSON.stringify(serverJson.engine),
  };

  fs.rmSync(stageDir, { recursive: true, force: true });
  fs.mkdirSync(path.join(stageDir, 'styles'), { recursive: true });
  fs.mkdirSync(path.join(stageDir, 'i18n'), { recursive: true });

  try {
    await esbuild.build({
      entryPoints: [path.join(WEB_DIR, 'src/main.ts')],
      outfile: path.join(stageDir, 'main.js'),
      bundle: true,
      format: 'esm',
      target: ['es2022'],
      platform: 'browser',
      sourcemap: true,
      minify: release,
      define,
    });

    // Copy static HTML, manifest, styles, MapLibre assets, icons, and translations.
    fs.copyFileSync(path.join(WEB_DIR, 'index.html'), path.join(stageDir, 'index.html'));
    fs.copyFileSync(path.join(WEB_DIR, 'manifest.webmanifest'), path.join(stageDir, 'manifest.webmanifest'));

    const rawCss = fs.readFileSync(path.join(WEB_DIR, 'styles/app.css'), 'utf8');
    if (release) {
      const transformed = await esbuild.transform(rawCss, { loader: 'css', minify: true });
      fs.writeFileSync(path.join(stageDir, 'styles/app.css'), transformed.code);
    } else {
      fs.writeFileSync(path.join(stageDir, 'styles/app.css'), rawCss);
    }

    const mlDist = path.join(REPO_ROOT, 'node_modules/maplibre-gl/dist');
    fs.copyFileSync(path.join(mlDist, 'maplibre-gl.css'), path.join(stageDir, 'styles/maplibre-gl.css'));
    fs.copyFileSync(path.join(mlDist, 'maplibre-gl-worker.mjs'), path.join(stageDir, 'maplibre-gl-worker.mjs'));

    copyDir(path.join(WEB_DIR, 'icons'), path.join(stageDir, 'icons'));

    for (const lang of ['de', 'fr', 'it']) {
      fs.copyFileSync(path.join(REPO_ROOT, 'shared/i18n', `${lang}.json`), path.join(stageDir, 'i18n', `${lang}.json`));
    }

    // Stamp a deterministic content hash across every built file (including i18n/*.json) into sw.js.
    const hash = crypto.createHash('sha256');
    for (const rel of listRelativeFiles(stageDir)) {
      hash.update(rel);
      hash.update('\0');
      hash.update(fs.readFileSync(path.join(stageDir, rel)));
    }
    const buildHash = hash.digest('hex').slice(0, 12);

    await esbuild.build({
      entryPoints: [path.join(WEB_DIR, 'src/sw/sw.ts')],
      outfile: path.join(stageDir, 'sw.js'),
      bundle: true,
      format: 'iife',
      target: ['es2022'],
      platform: 'browser',
      sourcemap: true,
      minify: release,
      define: {
        __SW_VERSION__: JSON.stringify(buildHash),
      },
    });

    const versionPayload = {
      builtAt: new Date().toISOString(),
      mode: release ? 'release' : 'dev',
    };
    fs.writeFileSync(path.join(stageDir, 'version.js'), `window.BUILD = ${JSON.stringify(versionPayload)};\n`);

    fs.rmSync(outDir, { recursive: true, force: true });
    fs.renameSync(stageDir, outDir);
  } catch (err) {
    fs.rmSync(stageDir, { recursive: true, force: true });
    throw err;
  }

  return {
    outDir,
    files: listRelativeFiles(outDir),
    tookMs: Date.now() - started,
  };
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = new Set(process.argv.slice(2));
  const result = await buildWeb({
    release: args.has('--release'),
    noConfig: args.has('--no-config'),
  });
  console.log(
    `Built ${result.files.length} files into ${path.relative(REPO_ROOT, result.outDir)} in ${result.tookMs} ms`,
  );
}
