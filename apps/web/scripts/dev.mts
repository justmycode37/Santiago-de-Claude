// Local dev server: builds apps/web/dist/, serves it, and rebuilds on file changes (npm run dev [-- port host]).
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { pipeline } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { DIST, ROOT, SRC, STATIC_DIRS, WEB, at, build, buildScripts, copyStatic } from './build.mts';
const TYPES: Record<string, string> = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.map': 'application/json',
  '.json': 'application/json',
  '.geojson': 'application/geo+json',
  '.md': 'text/markdown; charset=utf-8',
  '.webp': 'image/webp',
  '.avif': 'image/avif',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.mp4': 'video/mp4',
  '.wasm': 'application/wasm',
  '.webmanifest': 'application/manifest+json',
  '.onnx': 'application/octet-stream',
};
const time = () => new Date().toTimeString().slice(0, 8);
async function attempt(what: string, run: () => Promise<void> | void): Promise<void> {
  const started = Date.now();
  try {
    await run();
    console.log(`${time()}  ${what} (${Date.now() - started} ms)`);
  } catch (e) {
    console.error(`${time()}  ${what} failed: ${e instanceof Error ? e.message : e}`);
  }
}
export const serve =
  (dir: string) =>
  (req: http.IncomingMessage, res: http.ServerResponse): void => {
    let file: string, stat: fs.Stats | undefined;
    try {
      file = path.join(dir, path.normalize(decodeURIComponent(new URL(req.url ?? '/', 'http://x').pathname)));
      if (file !== dir && !file.startsWith(dir + path.sep)) return void res.writeHead(403).end();
      stat = fs.statSync(file, { throwIfNoEntry: false });
      if (stat?.isDirectory()) stat = fs.statSync((file = path.join(file, 'index.html')), { throwIfNoEntry: false });
    } catch {
      return void res.writeHead(400).end();
    }
    if (!stat?.isFile()) return void res.writeHead(404, { 'Content-Type': 'text/plain' }).end('Not found');
    // (a part of a file, as the map's engine asks for)
    const [, from, to] = /^bytes=(\d+)-(\d+)$/.exec(req.headers.range ?? '') ?? [],
      part = to && Number(to) < stat.size ? { start: Number(from), end: Number(to) } : undefined;
    res.writeHead(part ? 206 : 200, {
      'Content-Type': TYPES[path.extname(file).toLowerCase()] ?? 'application/octet-stream',
      'Content-Length': part ? part.end - part.start + 1 : stat.size,
      ...(part && { 'Content-Range': `bytes ${from}-${to}/${stat.size}` }),
      'Cache-Control': 'no-cache',
      'Cross-Origin-Opener-Policy': 'same-origin',
      'Cross-Origin-Embedder-Policy': 'credentialless',
    });
    if (req.method === 'HEAD') res.end();
    else pipeline(fs.createReadStream(file, part), res, () => {});
  };
if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const port = Number(process.argv[2] ?? process.env.PORT ?? 8000),
    host = process.argv[3] ?? process.env.HOST ?? '127.0.0.1';
  await attempt('built dist/', () => build({ clean: true }));
  let scripts = false,
    files = false,
    timer: NodeJS.Timeout | undefined;
  const changed = (isFiles: boolean) => {
    files ||= isFiles;
    scripts ||= !isFiles;
    clearTimeout(timer);
    timer = setTimeout(() => {
      const what = [files && 'files', (scripts || files) && 'scripts'].filter(Boolean).join(' and '),
        copy = files;
      scripts = files = false;
      void attempt(`rebuilt ${what}`, async () => {
        if (copy) copyStatic(false);
        await buildScripts();
      });
    }, 60);
  };
  fs.watch(SRC, { recursive: true }, () => changed(false));
  for (const dir of [WEB, path.join(WEB, 'styles'), path.join(ROOT, 'data/events'), path.join(ROOT, 'data/stops')])
    fs.watch(dir, (_e, n) => n && /\.(html|css|js|webmanifest)$/.test(n) && changed(true));
  fs.watch(path.join(ROOT, 'shared/i18n'), () => changed(false));
  for (const dir of [...Object.values(STATIC_DIRS), 'demo'])
    fs.watch(at(dir), { recursive: true }, () => changed(true));
  const label = host === '127.0.0.1' || host === '0.0.0.0' ? 'localhost' : host;
  http
    .createServer(serve(DIST))
    .listen(port, host, () =>
      console.log(
        `Serving apps/web/dist/ at http://${label}:${port}/  (sources: ${path.relative(ROOT, SRC).replaceAll('\\', '/')}/)`,
      ),
    );
}
