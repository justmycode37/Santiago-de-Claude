// The other sites the app loads from (unpkg, swisstopo, Mapterhorn, the engine…), answered from recordings on this
// machine over HTTPS and HTTP/2, so that a benchmark's browser fetches them through its own network stack: the
// throttled connection, its cache and the service worker all work as with the real sites, without their delays.
//
//   node tools/perf/replay-server.mjs <recordings dir> <port> <key.pem> <cert.pem>
//
// The browser is pointed here with --host-resolver-rules (tools/perf/map-load.mjs --replay does that). A request not
// recorded yet is fetched from the real site once and kept (in ~/perf-bench/bench.mjs's format: <sha1 of url>.json
// with status and headers, .bin with the body). Text and vector tiles are sent gzipped, images and fonts (binary/octet-stream) not: as the real sites send them.
import http2 from 'node:http2';
import fs from 'node:fs';
import zlib from 'node:zlib';
import crypto from 'node:crypto';

const [dir, port, key, cert] = process.argv.slice(2);
const gz = new Map();

async function record(url, file) {
  const r = await fetch(url, { signal: AbortSignal.timeout(60000) });
  const headers = Object.fromEntries(r.headers);
  for (const h of ['content-encoding', 'content-length', 'transfer-encoding', 'connection']) delete headers[h];
  const body = Buffer.from(await r.arrayBuffer());
  fs.writeFileSync(file + '.bin', body);
  fs.writeFileSync(file + '.json', JSON.stringify({ url, status: r.status, headers }));
}

http2.createSecureServer({ key: fs.readFileSync(key), cert: fs.readFileSync(cert), allowHTTP1: true }, async (req, res) => {
  const host = req.headers[':authority'] || req.headers.host;
  const url = `https://${host}${req.url}`;
  const cors = { 'access-control-allow-origin': req.headers.origin || '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' };
  if (req.method === 'OPTIONS') { res.writeHead(204, cors); return res.end(); }
  const file = dir + '/' + crypto.createHash('sha1').update(url).digest('hex');
  try {
    if (!fs.existsSync(file + '.json')) {
      if (req.method !== 'GET') { res.writeHead(404, cors); return res.end(); }
      await record(url, file);
    }
    const m = JSON.parse(fs.readFileSync(file + '.json', 'utf8'));
    const headers = { ...m.headers, ...cors };
    delete headers['set-cookie'];
    // sent now, as the real site would: a recording's own Date (and Age) would make it stale in the browser's cache
    headers.date = new Date().toUTCString();
    delete headers.age;
    for (const h of Object.keys(headers)) if (h.startsWith(':') || h === 'keep-alive' || h === 'connection') delete headers[h];
    let body = fs.readFileSync(file + '.bin');
    const type = String(headers['content-type'] || '');
    if (!/^(image\/|binary\/)/.test(type) && /gzip/.test(req.headers['accept-encoding'] || '') && body.length > 256) {
      if (!gz.has(file)) gz.set(file, zlib.gzipSync(body, { level: 6 }));
      body = gz.get(file);
      headers['content-encoding'] = 'gzip';
    }
    headers['content-length'] = body.length;
    res.writeHead(m.status, headers);
    res.end(req.method === 'HEAD' ? undefined : body);
  } catch (e) {
    res.writeHead(504, cors);
    res.end(String(e));
  }
}).listen(Number(port), '127.0.0.1');
