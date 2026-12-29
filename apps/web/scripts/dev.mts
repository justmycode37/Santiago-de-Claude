// Simple local static HTTP server + file watcher for apps/web development.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { buildWeb, DEFAULT_OUT_DIR, WEB_DIR } from './build.mts';

const PORT = Number(process.argv[2] || process.env.PORT || 8000);
const HOST = process.argv[3] || process.env.HOST || '127.0.0.1';

const MIME: Record<string, string> = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.webmanifest': 'application/manifest+json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.map': 'application/json; charset=utf-8',
};

let rebuilding = false;
let queued = false;

async function rebuild(): Promise<void> {
  if (rebuilding) {
    queued = true;
    return;
  }
  rebuilding = true;
  try {
    const res = await buildWeb({ release: false });
    console.log(`[dev] rebuilt ${res.files.length} files in ${res.tookMs} ms`);
  } catch (err) {
    console.error('[dev] build error:', err instanceof Error ? err.message : err);
  } finally {
    rebuilding = false;
    if (queued) {
      queued = false;
      void rebuild();
    }
  }
}

await rebuild();

const watchDirs = [path.join(WEB_DIR, 'src'), path.join(WEB_DIR, 'styles')];
let debounce: ReturnType<typeof setTimeout> | null = null;
for (const dir of watchDirs) {
  fs.watch(dir, { recursive: true }, () => {
    if (debounce) clearTimeout(debounce);
    debounce = setTimeout(() => void rebuild(), 120);
  });
}

const server = http.createServer((req, res) => {
  const urlPath = (req.url || '/').split('?')[0];
  const rel = urlPath === '/' ? 'index.html' : urlPath.replace(/^\/+/, '');
  const full = path.resolve(DEFAULT_OUT_DIR, rel);
  if (!full.startsWith(DEFAULT_OUT_DIR) || !fs.existsSync(full) || fs.statSync(full).isDirectory()) {
    res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Not found');
    return;
  }
  const ext = path.extname(full).toLowerCase();
  res.writeHead(200, {
    'Content-Type': MIME[ext] ?? 'application/octet-stream',
    'Cache-Control': 'no-store',
  });
  fs.createReadStream(full).pipe(res);
});

server.listen(PORT, HOST, () => {
  console.log(`[dev] serving http://${HOST}:${PORT} (watching apps/web/src and apps/web/styles)`);
});
