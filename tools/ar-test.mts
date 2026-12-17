// AR field test server (docs/ar-field-test.md): builds engine + site, proxies API + captures, exposes via Tailscale HTTPS.
// Usage: npm run ar-test -- [--data DIR] [--port 8097] [--engine-port 8096] [--https-port 10002] [--no-tailscale]
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { kanteClient, opt, sleep } from './lib.mts';

const ROOT = path.resolve(import.meta.dirname, '..');
const DATA = path.resolve(opt('--data', process.env.KANTE_DATA || path.join(ROOT, 'kante', 'data')));
const PORT = Number(opt('--port', '8097')), ENGINE_PORT = Number(opt('--engine-port', '8096'));
const HTTPS_PORT = Number(opt('--https-port', '10002')), TAILSCALE = !process.argv.includes('--no-tailscale');
const DIST = path.join(ROOT, 'dist'), REPLAYS = path.join(ROOT, 'tools', 'ar-replays');
const EXE = path.join(ROOT, 'kante', 'engine', 'target', 'release', process.platform === 'win32' ? 'kante.exe' : 'kante');
const TYPES: Record<string, string> = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8', '.json': 'application/json', '.geojson': 'application/geo+json',
  '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp',
  '.onnx': 'application/octet-stream', '.wasm': 'application/wasm', '.txt': 'text/plain; charset=utf-8',
  '.glb': 'model/gltf-binary', '.woff2': 'font/woff2',
};

function run(label: string, cmd: string, args: string[], cwd = ROOT) {
  console.log(`\n== ${label}`);
  if (spawnSync(cmd, args, { cwd, stdio: 'inherit' }).status !== 0) {
    console.error(`failed: ${cmd} ${args.join(' ')}`);
    process.exit(1);
  }
}

if (!fs.existsSync(path.join(DATA, 'built'))) {
  console.error(`No engine data in ${DATA} (needs built/).`);
  process.exit(1);
}
const liveKey = fs.existsSync(path.join(DATA, 'secrets', 'otd.json'));
run('Building engine', 'cargo', ['build', '--release', '-p', 'kante-server'], path.join(ROOT, 'kante', 'engine'));
run('Building site', process.execPath, ['scripts/build.mts']);

console.log(`\n== Starting engine on 127.0.0.1:${ENGINE_PORT}`);
const engine = spawn(
  EXE, ['serve', '--data', DATA, '--port', String(ENGINE_PORT), '--bind', '127.0.0.1', '--app', 'none'],
  { stdio: ['ignore', 'pipe', 'pipe'] },
);
const log = fs.createWriteStream(path.join(ROOT, 'tools', 'ar-test-engine.log'));
engine.stdout!.pipe(log);
engine.stderr!.pipe(log);

let stopping = false;
function stop(code = 0) {
  stopping = true;
  engine.kill();
  if (TAILSCALE) spawnSync('tailscale', ['serve', `--https=${HTTPS_PORT}`, 'off'], { stdio: 'ignore' });
  process.exit(code);
}
engine.on('exit', (code) => {
  if (!stopping) {
    console.error(`Engine stopped (${code}); see tools/ar-test-engine.log`);
    stop(1);
  }
});
for (const sig of ['SIGINT', 'SIGTERM'] as const) process.on(sig, () => stop());

for (let i = 0; ; i++) {
  try {
    await kanteClient(`http://127.0.0.1:${ENGINE_PORT}`).getMeta({});
    break;
  } catch { /* starting */ }
  if (i >= 299) {
    console.error('Engine timed out; see tools/ar-test-engine.log');
    stop(1);
  }
  await sleep(1000);
}
console.log('engine up');

http.createServer((req, res) => {
  const url = new URL(req.url || '/', 'http://x');
  if (url.pathname.startsWith('/kante.v1.Engine/') || url.pathname.startsWith('/s/')) {
    const up = http.request(
      { host: '127.0.0.1', port: ENGINE_PORT, path: req.url, method: req.method, headers: { ...req.headers, host: `127.0.0.1:${ENGINE_PORT}` } },
      (r) => {
        res.writeHead(r.statusCode || 502, r.headers);
        r.pipe(res);
      },
    );
    up.on('error', () => {
      res.writeHead(502);
      res.end('engine down');
    });
    req.pipe(up);
    return;
  }
  if (url.pathname === '/ar-capture' && req.method === 'POST') {
    const parts: Buffer[] = [];
    let size = 0;
    req.on('data', (c: Buffer) => {
      size += c.length;
      if (size < 64e6) parts.push(c);
    });
    req.on('end', () => {
      try {
        const body = Buffer.concat(parts).toString('utf8');
        if ((JSON.parse(body) as { format?: string }).format !== 'ar-capture/1') throw new Error('not a capture');
        const name = String(url.searchParams.get('name') || `ar-capture-${Date.now()}.json`).replace(/[^\w.-]/g, '_');
        fs.mkdirSync(REPLAYS, { recursive: true });
        fs.writeFileSync(path.join(REPLAYS, name), body);
        console.log(`capture saved: tools/ar-replays/${name}`);
        res.writeHead(200, { 'content-type': 'text/plain' });
        res.end('saved');
      } catch (e) {
        res.writeHead(400);
        res.end(String(e));
      }
    });
    return;
  }
  if (url.pathname === '/config.js') {
    const cfg = path.join(DIST, 'config.js'), own = fs.existsSync(cfg) ? fs.readFileSync(cfg, 'utf8') : '';
    const extra = "window.APP_CONFIG = Object.assign(window.APP_CONFIG || {}, "
      + "{ kanteUrl: location.origin, arCaptureUrl: location.origin + '/ar-capture' });";
    res.writeHead(200, { 'content-type': TYPES['.js'], 'cache-control': 'no-cache' });
    res.end(`${own}\n${extra}\n`);
    return;
  }
  let file = path.join(DIST, decodeURIComponent(url.pathname));
  if (!file.startsWith(DIST)) {
    res.writeHead(403);
    res.end();
    return;
  }
  if (fs.existsSync(file) && fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
  if (!fs.existsSync(file)) {
    res.writeHead(404);
    res.end('not found');
    return;
  }
  res.writeHead(200, { 'content-type': TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream', 'cache-control': 'no-cache' });
  fs.createReadStream(file).pipe(res);
}).listen(PORT, '127.0.0.1');

let base = `http://127.0.0.1:${PORT}`;
if (TAILSCALE) {
  const r = spawnSync('tailscale', ['serve', '--bg', `--https=${HTTPS_PORT}`, base], { encoding: 'utf8' });
  const st = spawnSync('tailscale', ['status', '--json'], { encoding: 'utf8' });
  const parsed = r.status === 0 && st.status === 0 ? (JSON.parse(st.stdout) as { Self?: { DNSName?: string } }) : null;
  const dns = String(parsed?.Self?.DNSName || '').replace(/\.$/, '');
  if (dns) base = `https://${dns}:${HTTPS_PORT}`;
  else console.error(`tailscale serve failed (${(r.stderr || r.stdout || '').trim()})`);
}
const liveInfo = liveKey ? 'yes' : `NO (${path.join(DATA, 'secrets', 'otd.json')} missing)`;
console.log(`\nOpen on phone: ${base}/?ardebug=1\nLive data: ${liveInfo} · Captures -> tools/ar-replays/ · Ctrl+C stops.`);
