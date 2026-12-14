// An engine to try the app against before the real one has what a stream waits for (docs/dach/app-identity.md): it
// passes every call on to an engine that runs (the reference engine of main), and adds what that one has not:
//   --tiles <dir>     a set of platform tiles (tools/dach/platform-tiles.mts: <dir>/tileset.json and the files under
//                     its path), listed in the meta and served; a tile that is not there is 204, a path of another
//                     set 404
//   --stale-first     the first meta lists the set under a path that is gone, the next ones the right one (an engine
//                     restarted with another build while the app is open)
//   --world <file>    a module of constructed answers: `export function meta(m)` changes the meta (regions), `export
//                     function answer(call, request)` returns an answer's message, { refuse: [code, message] }, or
//                     nothing (passed on). tools/dach/world-dach.mjs has stations of Germany and Austria.
//   --no-upstream     no engine behind it: what the world does not answer is refused (code 14)
// Every request is listed on stdout as JSON lines ({ call, ... } and { tile, status, bytes }) with --log.
//
//   node tools/dach/mock-engine.mjs --engine http://127.0.0.1:8101 --port 8111 --tiles ~/dach-h/tiles
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import zlib from 'node:zlib';
import { pathToFileURL } from 'node:url';
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import * as pb from '../../src/gen/kante/v1/engine_pb.js';
import { CALLS, answer, asked, call as ask, frame, frames, refusal } from './grpc-web.mjs';

const args = process.argv.slice(2);
const opt = (name) => { const i = args.indexOf('--' + name); return i < 0 ? null : args[i + 1]; };
const flag = (name) => args.includes('--' + name);
const upstream = flag('no-upstream') ? null : (opt('engine') || 'http://127.0.0.1:8101').replace(/\/$/, '');
const port = Number(opt('port') || 8111);
const tilesDir = opt('tiles');
const set = tilesDir ? JSON.parse(fs.readFileSync(path.join(tilesDir, 'tileset.json'), 'utf8')) : null;
if (flag('no-upstream') && opt('world')) console.error('(a world that rewrites the engine\'s own answers needs the engine: its trips are refused)');
const world = opt('world') ? await import(pathToFileURL(path.resolve(opt('world'))).href) : null;
const log = flag('log') ? (o) => console.log(JSON.stringify(o)) : () => {};
let metas = 0;

const CORS = { 'access-control-allow-origin': '*', 'access-control-allow-methods': '*', 'access-control-allow-headers': '*', 'access-control-expose-headers': 'grpc-status,grpc-message', 'access-control-max-age': '86400' };
const GRPC = { ...CORS, 'content-type': 'application/grpc-web+proto' };
const coord = ([lng, lat]) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lng * 1e7) });

/** The meta as this engine gives it: the one behind it (or an empty one), with the tiles and what the world adds. */
function metaOf(bytes) {
  const m = bytes ? fromBinary(pb.MetaSchema, bytes) : create(pb.MetaSchema, { feedVersion: 'mock', validFrom: '2026-12-01', validTo: '2026-12-31', features: [] });
  if (set) {
    const stale = flag('stale-first') && metas === 0;
    m.tiles.push(create(pb.TileSetSchema, { kind: set.kind, path: stale ? set.path.replace(/[^/]+$/, '0000000000000000') : set.path, zoom: set.zoom, format: set.format,
      ...(set.bounds ? { bounds: { southWest: coord([set.bounds[0], set.bounds[1]]), northEast: coord([set.bounds[2], set.bounds[3]]) } } : {}) }));
  }
  metas++;
  world?.meta?.(m, { create, pb, coord });
  return Buffer.concat([frame(toBinary(pb.MetaSchema, m)), frame(new TextEncoder().encode('grpc-status: 0\r\n'), 0x80)]);
}

const read = (req) => new Promise((ok, no) => { const parts = []; req.on('data', (c) => parts.push(c)); req.on('end', () => ok(Buffer.concat(parts))); req.on('error', no); });

/** A tile: its file, 204 where the set has none there, 404 for a path that is not the set's. */
function tile(req, res, url) {
  const at = set && url.pathname.startsWith(set.path + '/') ? url.pathname.slice(set.path.length + 1) : null;
  if (at == null || !/^\d+\/\d+\/\d+\.\w+$/.test(at)) { res.writeHead(404, CORS).end(); log({ tile: url.pathname, status: 404 }); return; }
  const file = path.join(tilesDir, set.path.slice(1), at);
  if (!fs.existsSync(file)) { res.writeHead(204, { ...CORS, 'cache-control': 'public, max-age=31536000, immutable' }).end(); log({ tile: at, status: 204, bytes: 0 }); return; }
  const raw = fs.readFileSync(file), gz = /\bgzip\b/.test(String(req.headers['accept-encoding'] || ''));
  const body = gz ? zlib.gzipSync(raw) : raw;
  res.writeHead(200, { ...CORS, 'content-type': 'application/octet-stream', 'cache-control': 'public, max-age=31536000, immutable', 'content-length': body.length, ...(gz ? { 'content-encoding': 'gzip' } : {}) }).end(body);
  log({ tile: at, status: 200, bytes: body.length, raw: raw.length });
}

async function rpc(req, res, name) {
  const body = await read(req), call = CALLS[name];
  let request = null;
  try { request = call ? asked(name, new Uint8Array(body)) : null; } catch { /* (not a message this build knows: passed on as it is) */ }
  log({ call: name, request });
  const own = request && world?.answer ? await world.answer(name, request, { create, pb, coord, upstream: (n, r) => ask(upstream, n, r) }) : undefined;
  if (own !== undefined && own !== null) {
    res.writeHead(200, GRPC).end(own.refuse ? refusal(own.refuse[0], own.refuse[1]) : answer(name, own));
    return;
  }
  if (!upstream) {
    res.writeHead(200, GRPC).end(name === 'GetMeta' ? metaOf(null) : refusal(14, 'mock engine: no answer made for ' + name));
    return;
  }
  const headers = Object.fromEntries(Object.entries(req.headers).filter(([k]) => !['host', 'connection', 'content-length', 'accept-encoding', 'origin', 'referer'].includes(k)));
  const up = await fetch(upstream + req.url, { method: 'POST', headers, body });
  const out = { ...CORS };
  for (const k of ['content-type', 'grpc-status', 'grpc-message']) if (up.headers.get(k) != null) out[k] = up.headers.get(k);
  if (name === 'GetMeta' && up.ok && (set || world?.meta)) {
    const message = frames(new Uint8Array(await up.arrayBuffer())).find((f) => !(f.flag & 0x80));
    if (message) { res.writeHead(200, out).end(metaOf(message.bytes)); return; }
    res.writeHead(up.status, out).end();
    return;
  }
  res.writeHead(up.status, out);
  // (a stream is passed on as it comes)
  if (up.body) for await (const chunk of up.body) res.write(chunk);
  res.end();
}

http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');
  if (req.method === 'OPTIONS') { res.writeHead(200, CORS).end(); return; }
  const m = /^\/kante\.v1\.Engine\/(\w+)$/.exec(url.pathname);
  if (req.method === 'POST' && m) { rpc(req, res, m[1]).catch((e) => { log({ call: m[1], error: String(e) }); if (!res.headersSent) res.writeHead(502, CORS); res.end(); }); return; }
  if (req.method === 'GET' && url.pathname.startsWith('/tiles/')) { tile(req, res, url); return; }
  res.writeHead(404, CORS).end();
}).listen(port, '127.0.0.1', () => console.error(`mock engine on http://127.0.0.1:${port}` + (upstream ? ` before ${upstream}` : '') + (set ? `, tiles ${set.path}` : '')));
