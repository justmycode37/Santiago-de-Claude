// AR field test server (docs/ar-field-test.md): builds engine + site, proxies API + captures, exposes via Tailscale HTTPS.
// Usage: npm run ar-test -- [--data DIR] [--port 8097] [--engine-port 8096] [--https-port 10002] [--no-tailscale]
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { die, kanteClient, kv, opt, sleep } from './lib.mts';

const ROOT = path.resolve(import.meta.dirname, '..'),
  DIST = path.join(ROOT, 'apps/web/dist'),
  REPLAYS = path.join(ROOT, 'tools', 'ar-replays');
const DATA = path.resolve(opt('--data', process.env.KANTE_DATA || path.join(ROOT, 'engine', 'data')));
const PORT = +opt('--port', '8097'),
  ENGINE_PORT = +opt('--engine-port', '8096'),
  HTTPS_PORT = +opt('--https-port', '10002');
const TAILSCALE = !process.argv.includes('--no-tailscale');
const EXE = path.join(ROOT, 'engine/rust', 'target', 'release', process.platform === 'win32' ? 'kante.exe' : 'kante');
const TYPES = kv(
  [
    '.html=text/html; charset=utf-8|.js=text/javascript; charset=utf-8|.mjs=text/javascript; charset=utf-8|.css=text/css; charset=utf-8',
    '.json=application/json|.geojson=application/geo+json|.svg=image/svg+xml|.png=image/png|.jpg=image/jpeg|.webp=image/webp',
    '.onnx=application/octet-stream|.wasm=application/wasm|.txt=text/plain; charset=utf-8|.glb=model/gltf-binary|.woff2=font/woff2',
  ].join('|'),
  '|',
  '=',
);
const send = (res: http.ServerResponse, code: number, body = '', h?: http.OutgoingHttpHeaders) =>
  res.writeHead(code, h).end(body);
const run = (label: string, cmd: string, args: string[], cwd = ROOT) => {
  console.log(`\n== ${label}`);
  if (spawnSync(cmd, args, { cwd, stdio: 'inherit' }).status !== 0) die(`failed: ${cmd} ${args.join(' ')}`);
};
if (!fs.existsSync(path.join(DATA, 'client', 'release.json'))) die(`No packed client release in ${DATA}/client.`);
const liveKey = fs.existsSync(path.join(DATA, 'secrets', 'otd.json'));
run('Building engine', 'cargo', ['build', '--release', '-p', 'kante-server'], path.join(ROOT, 'engine/rust'));
run('Building site', process.execPath, ['apps/web/scripts/build.mts']);
console.log(`\n== Starting engine on 127.0.0.1:${ENGINE_PORT}`);
const engine = spawn(
  EXE,
  ['serve', '--data', DATA, '--port', String(ENGINE_PORT), '--bind', '127.0.0.1', '--app', 'none'],
  { stdio: ['ignore', 'pipe', 'pipe'] },
);
const log = fs.createWriteStream(path.join(ROOT, 'tools', 'ar-test-engine.log'));
engine.stdout!.pipe(log);
engine.stderr!.pipe(log);
let stopping = false;
const stop = (code = 0, msg?: string) => {
  if (msg) console.error(msg);
  stopping = true;
  engine.kill();
  if (TAILSCALE) spawnSync('tailscale', ['serve', `--https=${HTTPS_PORT}`, 'off'], { stdio: 'ignore' });
  process.exit(code);
};
engine.on('exit', (code) => !stopping && stop(1, `Engine stopped (${code}); see tools/ar-test-engine.log`));
for (const sig of ['SIGINT', 'SIGTERM'] as const) process.on(sig, () => stop());
for (let i = 0; ; i++) {
  try {
    await kanteClient(`http://127.0.0.1:${ENGINE_PORT}`).getMeta({});
    break;
  } catch {}
  if (i >= 299) stop(1, 'Engine timed out; see tools/ar-test-engine.log');
  await sleep(1000);
}
console.log('engine up');
http
  .createServer((req, res) => {
    const url = new URL(req.url || '/', 'http://x');
    if (
      /^\/kante\.v1\.Engine\/(GetFormation|GetMeta)$/.test(url.pathname) ||
      /^\/(client|live|j)\//.test(url.pathname)
    ) {
      const opts = {
        host: '127.0.0.1',
        port: ENGINE_PORT,
        path: req.url,
        method: req.method,
        headers: { ...req.headers, host: `127.0.0.1:${ENGINE_PORT}` },
      };
      return void req.pipe(
        http
          .request(opts, (r) => r.pipe(res.writeHead(r.statusCode || 502, r.headers)))
          .on('error', () => send(res, 502, 'engine down')),
      );
    }
    if (url.pathname === '/ar-capture' && req.method === 'POST') {
      const parts: Buffer[] = [];
      let size = 0;
      req.on('data', (c: Buffer) => (size += c.length) < 64e6 && parts.push(c));
      return void req.on('end', () => {
        try {
          const body = Buffer.concat(parts).toString('utf8');
          if ((JSON.parse(body) as { format?: string }).format !== 'ar-capture/1') throw new Error('not a capture');
          const name = String(url.searchParams.get('name') || `ar-capture-${Date.now()}.json`).replace(/[^\w.-]/g, '_');
          fs.mkdirSync(REPLAYS, { recursive: true });
          fs.writeFileSync(path.join(REPLAYS, name), body);
          console.log(`capture saved: tools/ar-replays/${name}`);
          send(res, 200, 'saved', { 'content-type': 'text/plain' });
        } catch (e) {
          send(res, 400, String(e));
        }
      });
    }
    if (url.pathname === '/config.js') {
      const cfg = path.join(DIST, 'config.js'),
        own = fs.existsSync(cfg) ? fs.readFileSync(cfg, 'utf8') : '';
      const extra =
        "window.APP_CONFIG = Object.assign(window.APP_CONFIG || {}, { kanteUrl: location.origin, arCaptureUrl: location.origin + '/ar-capture' });";
      return void send(res, 200, `${own}\n${extra}\n`, { 'content-type': TYPES['.js'], 'cache-control': 'no-cache' });
    }
    let file = path.join(DIST, decodeURIComponent(url.pathname));
    if (!file.startsWith(DIST)) return void send(res, 403);
    if (fs.existsSync(file) && fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
    if (!fs.existsSync(file)) return void send(res, 404, 'not found');
    fs.createReadStream(file).pipe(
      res.writeHead(200, {
        'content-type': TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream',
        'cache-control': 'no-cache',
      }),
    );
  })
  .listen(PORT, '127.0.0.1');
let base = `http://127.0.0.1:${PORT}`;
if (TAILSCALE) {
  const r = spawnSync('tailscale', ['serve', '--bg', `--https=${HTTPS_PORT}`, base], { encoding: 'utf8' });
  const st = spawnSync('tailscale', ['status', '--json'], { encoding: 'utf8' });
  const raw =
    r.status === 0 && st.status === 0 ? (JSON.parse(st.stdout) as { Self?: { DNSName?: string } }).Self?.DNSName : '';
  const dns = String(raw || '').replace(/\.$/, '');
  if (dns) base = `https://${dns}:${HTTPS_PORT}`;
  else console.error(`tailscale serve failed (${(r.stderr || r.stdout || '').trim()})`);
}
const liveInfo = liveKey ? 'yes' : `NO (${path.join(DATA, 'secrets', 'otd.json')} missing)`;
console.log(
  `\nOpen on phone: ${base}/?ardebug=1\nLive data: ${liveInfo} · Captures -> tools/ar-replays/ · Ctrl+C stops.`,
);
